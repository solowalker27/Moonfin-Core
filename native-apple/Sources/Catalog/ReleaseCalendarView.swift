import SwiftUI

struct ReleaseCalendarView: View {
    let client: ReleaseCalendarClient
    let libraries: [MediaItem]
    let availability: ReleaseCalendarAvailability
    var opensFullMonth = false
    @Environment(\.calendar) private var userCalendar
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.releaseCalendarAgendaAccounts) private var agendaAccounts
    @Environment(\.kidsModePolicy) private var agendaKidsMode
    #if os(iOS)
    @Environment(\.catalogDetailDestination) private var countdownSeriesDetails
    @Environment(\.releaseCalendarPlayback) private var countdownPlayback
    @State private var featuredActionRequest: FeaturedCountdownScope?
    @State private var featuredActionFailure: FeaturedCountdownScope?
    @State private var featuredRequestDestination: FeaturedCountdownRequestDestination?
    @State private var countdownSeriesRequest: CountdownSeriesScope?
    @State private var countdownSeriesFailure: CountdownSeriesScope?
    @State private var countdownSeriesDestination: (scope: CountdownSeriesScope, series: MediaItem)?
    @State private var countdownMovieRequest: CountdownMovieScope?
    @State private var countdownMovieFailure: CountdownMovieScope?
    @State private var countdownMovieDestination: CountdownMovieDestination?

    private enum FeaturedCountdownIntent { case play, request }

    private struct FeaturedCountdownScope: Equatable {
        enum Target: Equatable {
            case play(String)
            case request(SeerrKind, Int, UUID?)

            var intent: FeaturedCountdownIntent {
                switch self {
                case .play: .play
                case .request: .request
                }
            }
        }

        let session: ServerSession
        let profile: UUID
        let query: Query
        let entriesRevision: Int
        let releaseID: String
        let target: Target
    }

    private struct FeaturedCountdownRequestDestination {
        let scope: FeaturedCountdownScope
        let title: SeerrTitle
        let viewer: SeerrIssueUser
    }

    private struct CountdownMovieScope: Equatable {
        enum Target: Equatable {
            case local(String)
            case seerr(tmdbID: Int, authorizationID: UUID?)
        }

        let session: ServerSession
        let profile: UUID
        let query: Query
        let entriesRevision: Int
        let releaseID: String
        let target: Target
    }

    private struct CountdownMovieDestination {
        enum Route {
            case local(MediaItem)
            case seerr(SeerrTitle, SeerrIssueUser)
        }

        let scope: CountdownMovieScope
        let route: Route
    }

    private struct CountdownSeriesScope: Equatable {
        let session: ServerSession
        let profile: UUID
        let query: Query
        let entriesRevision: Int
        let releaseID: String
        let parentID: String
    }

    private struct InlineReminderViewer: Equatable {
        let session: ServerSession
        let profile: UUID
    }

    private enum InlineReminderPlacement: Equatable {
        case agenda(ReleaseCalendarAgendaPeriod)
        case countdown

        var accessibilityPrefix: String {
            switch self {
            case .agenda: "calendar.agenda.reminder."
            case .countdown: "calendar.countdown.reminder."
            }
        }
    }

    private struct InlineReminderScope: Equatable {
        let viewer: InlineReminderViewer
        let placement: InlineReminderPlacement
        let query: Query
        let entriesRevision: Int
        let releaseID: String
        let key: String
    }

    @State private var inlineReminderSnapshot: (viewer: InlineReminderViewer, keys: Set<String>)?
    @State private var inlineReminderRead: UUID?
    @State private var inlineReminderMutation: Task<Void, Never>?
    @State private var showsInlineReminderError = false
    @State private var tabletRelease: TabletRelease?
    @State private var tabletAgendaSelection: String?

    private struct TabletRelease {
        let entry: ReleaseCalendarEntry
        let presentation: ReleaseCalendarPresentation
    }
    #endif
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var preferenceData = Data()
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @State private var showsSettings = false
    @State private var month = Date.now
    @State private var entries: [ReleaseCalendarEntry] = []
    @State private var filter = ReleaseCalendarFilter()
    @State private var selectedDay: Date?
    @State private var localDisplay: ReleaseCalendarDisplay?
    @State private var agendaPeriod = ReleaseCalendarAgendaPeriod.upcoming
    @State private var agendaDay = Date.now
    @State private var loadedAgendaQuery: Query?
    @AppStorage("calendarDisplay") private var legacyDisplay = ReleaseCalendarDisplay.agenda
    @State private var loading = false
    @State private var error: String?
    @State private var retry = 0
    @State private var loadRequest: UUID?
    @State private var entriesRevision = 0
    @State private var completedProgressRevision: Int?
    @State private var progress: [String: ReleaseCalendarSeriesProgress] = [:]
    @AppStorage("calendarScope") private var legacyScope = ReleaseCalendarScope.everything
    @AppStorage("calendarSpoilerSafe") private var legacySpoilerSafe = false
    @AppStorage("calendarIncludeUnmonitored") private var legacyIncludeUnmonitored = false

    #if os(tvOS)
    @Environment(\.catalogDetailDestination) private var tvAgendaDetails
    @State private var tvAgendaDestination: TVAgendaDestination?
    @State private var openingTVAgendaSeries = false
    @State private var tvAgendaSeriesFailure: String?
    @FocusState private var tvAgendaFocus: TVAgendaFocus?

    private enum TVAgendaFocus: Hashable {
        case release(String), fullCalendar
    }

    private enum TVAgendaDestination {
        case release(ReleaseCalendarEntry, ReleaseCalendarPresentation), series(MediaItem, releaseID: String), fullCalendar

        var focus: TVAgendaFocus {
            switch self {
            case .release(let entry, _): .release(entry.id)
            case .series(_, let releaseID): .release(releaseID)
            case .fullCalendar: .fullCalendar
            }
        }
    }
    #endif

    private var accountID: String { client.server.session.accountID }
    private var preferences: ReleaseCalendarPreferences.Options {
        ReleaseCalendarPreferences(data: preferenceData).options(accountID: accountID)
    }
    private var usesViewerCalendarViews: Bool { ReleaseCalendarViewPreferences.applies(to: client.server.session) }

    private var isExactViewer: Bool {
        #if os(iOS)
        agendaAccounts?.active == client.server.session
        #else
        false
        #endif
    }

    private var viewPreferences: ReleaseCalendarViewPreferences {
        if usesViewerCalendarViews {
            guard isExactViewer else { return .init() }
            return preferences.viewPreferences ?? .init()
        }
        return .init(display: legacyDisplay, scope: legacyScope, spoilerSafe: legacySpoilerSafe,
                     includeUnmonitored: legacyIncludeUnmonitored)
    }

    private func viewBinding<Value>(_ keyPath: WritableKeyPath<ReleaseCalendarViewPreferences, Value>,
                                    legacy: Binding<Value>) -> Binding<Value> {
        Binding(get: { viewPreferences[keyPath: keyPath] }, set: { value in
            if !usesViewerCalendarViews {
                legacy.wrappedValue = value
                return
            }
            guard isExactViewer else { return }
            var saved = ReleaseCalendarPreferences(data: preferenceData)
            var options = saved.options(accountID: accountID)
            var view = options.viewPreferences ?? .init()
            view[keyPath: keyPath] = value
            options.viewPreferences = view
            saved.save(options, accountID: accountID)
            preferenceData = saved.data
        })
    }

    private var calendar: Calendar { preferences.weekStart.calendar(basedOn: userCalendar) }
    private var usesSavedLibraryFilter: Bool { ReleaseCalendarLibrarySelection.supports(client.server.session.kind) }
    private var calendarLibraries: [MediaItem] {
        usesSavedLibraryFilter ? ReleaseCalendarLibrarySelection.eligible(libraries) : libraries
    }

    private var window: ReleaseCalendarWindow { ReleaseCalendarWindow(monthContaining: month, calendar: calendar) }
    private var display: ReleaseCalendarDisplay { opensFullMonth ? (localDisplay ?? .month) : viewPreferences.display }
    private var showingMonth: Bool { display == .month }
    private var showsAgendaPeriods: Bool {
        #if os(iOS)
        display == .agenda && client.server.session.kind == .jellyfin
            && (UIDevice.current.userInterfaceIdiom == .phone || usesTabletAgendaLayout)
        #elseif os(tvOS)
        display == .agenda && client.server.session.kind == .jellyfin
        #else
        false
        #endif
    }

    #if os(iOS)
    private var inlineReminderViewer: InlineReminderViewer? {
        let session = client.server.session
        guard session.kind == .jellyfin, !session.token.isEmpty, availability.supportsReminders,
              preferences.offersReminders, agendaKidsMode.allows(.calendar), let agendaAccounts,
              agendaAccounts.active == session else { return nil }
        return .init(session: session, profile: agendaAccounts.activeProfileRevision)
    }

    private var showsInlineCountdownReminders: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && display == .countdown
            && !waitingForReleases && !waitingForProgress && error == nil
    }

    private var featuredCountdownReminderEntry: ReleaseCalendarEntry? {
        guard showsInlineCountdownReminders else { return nil }
        let countdown = ReleaseCalendarCountdown(entries: visibleEntries, now: .now, calendar: calendar)
        guard countdown.target != nil, let featured = countdown.featured,
              featured.playableID == nil, featured.reminderKey != nil else { return nil }
        return featured
    }

    private var inlineReminderReadViewer: InlineReminderViewer? {
        guard let viewer = inlineReminderViewer else { return nil }
        if showsAgendaPeriods {
            return entries.contains { $0.playableID == nil && $0.reminderKey != nil } ? viewer : nil
        }
        return featuredCountdownReminderEntry == nil ? nil : viewer
    }
    #endif

    private var displayedDay: Date? {
        if let selectedDay { return selectedDay }
        guard opensFullMonth else { return nil }
        let today = calendar.startOfDay(for: .now)
        return window.includes(today) ? today : nil
    }

    private var effectiveFilter: ReleaseCalendarFilter {
        var current = filter
        current.scope = viewPreferences.scope
        current.spoilerSafe = viewPreferences.spoilerSafe
        current.showSpecials = preferences.showsSpecials
        if usesSavedLibraryFilter { current.libraryIDs = preferences.libraryIDs }
        let movieFormats = HomeLayout(data: layoutData).releaseCalendar(accountID: accountID).releases
        current.releases = preferences.visibleReleases(movieReleases: movieFormats)
        return current
    }

    private var visibleEntries: [ReleaseCalendarEntry] {
        let current = effectiveFilter
        return entries.filter { current.allows($0, progress: progress) }
    }

    private var byDay: [Date: [ReleaseCalendarEntry]] {
        Dictionary(grouping: visibleEntries) { calendar.startOfDay(for: $0.date) }
    }

    private var query: Query {
        let dateRange: ReleaseCalendarWindow
        if showsAgendaPeriods || display == .countdown {
            dateRange = .configuredRange(containing: showsAgendaPeriods ? agendaDay : .now,
                                         calendar: calendar, configuration: availability.countdown)
        } else {
            dateRange = window
        }
        return Query(window: dateRange, unmonitored: viewPreferences.includeUnmonitored, retry: retry,
                     agendaOwner: showsAgendaPeriods ? client.server.session : nil)
    }
    private var progressQuery: ProgressQuery { ProgressQuery(enabled: effectiveFilter.requiresProgress, revision: entriesRevision) }

    private var waitingForProgress: Bool {
        progressQuery.enabled && !entries.isEmpty && completedProgressRevision != entriesRevision
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: display == .countdown ? 20 : 60)) { context in
            calendarContent(now: context.date)
                .onChange(of: showsAgendaPeriods ? calendar.startOfDay(for: context.date) : nil) { _, day in
                    if let day { agendaDay = day }
                }
        }
        .navigationTitle("Release Calendar")
        .toolbar {
            Menu("Calendar Options", systemImage: "ellipsis.circle") {
                Button("Today", systemImage: "calendar") {
                    month = .now
                    selectedDay = calendar.startOfDay(for: .now)
                    if showsAgendaPeriods { agendaPeriod = .upcoming }
                }
                Menu("Calendar Layout") {
                    ForEach(ReleaseCalendarDisplay.allCases) { choice in
                        Button {
                            if choice == .agenda { agendaDay = .now }
                            if opensFullMonth {
                                localDisplay = choice
                            } else {
                                viewBinding(\.display, legacy: $legacyDisplay).wrappedValue = choice
                            }
                            if choice == .month, selectedDay == nil {
                                let today = calendar.startOfDay(for: .now)
                                selectedDay = window.includes(today) ? today : window.interval.start
                            }
                        } label: {
                            if choice == display {
                                Label(choice.title, systemImage: "checkmark")
                            } else {
                                Text(choice.title)
                            }
                        }
                    }
                }
                let scope = viewBinding(\.scope, legacy: $legacyScope)
                Toggle("My Shows Only", isOn: Binding(
                    get: { scope.wrappedValue == .myShows },
                    set: { scope.wrappedValue = $0 ? .myShows : .everything }
                ))
                Toggle("Spoiler Safe", isOn: viewBinding(\.spoilerSafe, legacy: $legacySpoilerSafe))
                Toggle("Include Specials", isOn: Binding(
                    get: { preferences.showsSpecials },
                    set: { value in
                        var stored = ReleaseCalendarPreferences(data: preferenceData)
                        var options = preferences
                        options.showsSpecials = value
                        stored.save(options, accountID: accountID)
                        preferenceData = stored.data
                    }
                ))
                Toggle("Include Unmonitored", isOn: viewBinding(\.includeUnmonitored, legacy: $legacyIncludeUnmonitored))
                Menu("Release Types") { ReleaseCalendarSourceSettings(accountID: accountID) }
                Button("Calendar Settings", systemImage: "gearshape") { showsSettings = true }
                if !calendarLibraries.isEmpty || (usesSavedLibraryFilter && !preferences.libraryIDs.isEmpty) {
                    Menu("Libraries") {
                        if usesSavedLibraryFilter {
                            ReleaseCalendarLibrarySelection(accountID: accountID, libraries: calendarLibraries)
                        } else {
                            ForEach(calendarLibraries) { library in
                                Toggle(library.name, isOn: binding(library.id, through: $filter.libraryIDs))
                            }
                        }
                    }
                    .accessibilityIdentifier("calendar.options.libraries")
                }
            }
            .accessibilityIdentifier("calendar.options")
        }
        .sheet(isPresented: $showsSettings) {
            NavigationStack {
                ReleaseCalendarSettingsView(accountID: accountID, seerrClient: client.seerrClient,
                                            supportsReminders: availability.supportsReminders,
                                            calendarLibrarySession: client.server.session)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showsSettings = false }
                        }
                    }
            }
        }
        #if os(tvOS)
        .navigationDestination(isPresented: Binding(get: { tvAgendaDestination != nil },
                                                    set: { if !$0 { closeTVAgendaDestination() } })) {
            Group {
                switch tvAgendaDestination {
                case .release(let entry, let presentation):
                    releaseDetails(entry, presentation: presentation, close: closeTVAgendaDestination)
                case .series(let series, _):
                    tvAgendaDetails?(series)
                case .fullCalendar:
                    ReleaseCalendarView(client: client, libraries: libraries, availability: availability, opensFullMonth: true)
                case nil:
                    EmptyView()
                }
            }
            .onExitCommand(perform: closeTVAgendaDestination)
        }
        #endif
        .task(id: query) { await load() }
        .task(id: progressQuery) { await loadProgress() }
        #if os(iOS)
        .navigationDestination(isPresented: Binding(get: { countdownSeriesDestination != nil }, set: { presented in
            if !presented { countdownSeriesDestination = nil }
        })) {
            if let destination = countdownSeriesDestination,
               agendaAccounts?.active == destination.scope.session,
               agendaAccounts?.activeProfileRevision == destination.scope.profile,
               agendaKidsMode.allows(.calendar), agendaKidsMode.allows(destination.series) {
                countdownSeriesDetails?(destination.series)
            }
        }
        .task(id: countdownSeriesRequest) { [scope = countdownSeriesRequest] in
            if let scope { await openCountdownSeries(scope) }
        }
        .navigationDestination(isPresented: Binding(get: { countdownMovieDestination != nil }, set: { presented in
            if !presented { countdownMovieDestination = nil }
        })) {
            if let destination = countdownMovieDestination, authorizesCountdownMovie(destination.scope) {
                switch destination.route {
                case .local(let movie):
                    if agendaKidsMode.allows(movie) { countdownSeriesDetails?(movie) }
                case .seerr(let title, let viewer):
                    SeerrTitleView(client: client.seerrClient, initial: title, issueUser: viewer,
                                   acceptsScopedDetail: { returned in
                        authorizesCountdownMovie(destination.scope) &&
                            matchesUnlinkedCountdownMovie(returned, tmdbID: title.tmdbID)
                    })
                }
            }
        }
        .task(id: countdownMovieRequest) { [scope = countdownMovieRequest] in
            if let scope { await openCountdownMovie(scope) }
        }
        .task(id: featuredActionRequest) { [scope = featuredActionRequest] in
            if let scope { await performFeaturedAction(scope) }
        }
        .navigationDestination(isPresented: Binding(get: { featuredRequestDestination != nil }, set: { presented in
            if !presented { featuredRequestDestination = nil }
        })) {
            if let destination = featuredRequestDestination,
               case .request(let kind, let tmdbID, _) = destination.scope.target,
               featuredActionRelease(destination.scope) != nil {
                SeerrTitleView(client: client.seerrClient, initial: destination.title, issueUser: destination.viewer,
                               acceptsScopedDetail: { returned in
                    featuredActionRelease(destination.scope) != nil &&
                        matchesFeaturedRequest(returned, kind: kind, tmdbID: tmdbID)
                })
            }
        }
        .navigationDestination(isPresented: Binding(get: { tabletRelease != nil }, set: { presented in
            if !presented { tabletRelease = nil }
        })) {
            if let tabletRelease {
                releaseDetails(tabletRelease.entry, presentation: tabletRelease.presentation)
            }
        }
        .onChange(of: agendaPeriod) { _, _ in
            if usesTabletAgendaLayout { tabletAgendaSelection = nil }
        }
        .task(id: inlineReminderReadViewer) { await loadInlineReminders() }
        .refreshable {
            await load(force: true)
            await loadInlineReminders()
        }
        .onDisappear { inlineReminderMutation?.cancel() }
        .alert("Release Reminder", isPresented: $showsInlineReminderError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Couldn't save the reminder")
        }
        #endif
    }

    @ViewBuilder
    private func calendarContent(now: Date) -> some View {
        #if os(iOS)
        if usesTabletMonthLayout {
            tabletMonth(now: now)
        } else if usesTabletAgendaLayout {
            tabletAgenda(now: now)
        } else {
            releaseList(now: now)
        }
        #else
        releaseList(now: now)
        #endif
    }

    #if os(iOS)
    private var usesJellyfinTabletLayout: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && client.server.session.kind == .jellyfin
    }

    private var usesTabletMonthLayout: Bool { usesJellyfinTabletLayout && showingMonth }
    private var usesTabletAgendaLayout: Bool { usesJellyfinTabletLayout && display == .agenda }

    private func tabletAgenda(now: Date) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let spacing: CGFloat = 24
            let minimumPreviewWidth: CGFloat = 300
            let minimumListWidth: CGFloat = 360
            let availableWidth = width - 2 * CatalogLayout.inset - spacing
            if availableWidth >= minimumListWidth + minimumPreviewWidth, width >= geometry.size.height {
                let days = byDay
                let entry = tabletAgendaEntry(byDay: days, now: now)
                VStack(spacing: 12) {
                    agendaPicker
                        .padding(.horizontal, CatalogLayout.inset)
                    HStack(alignment: .top, spacing: spacing) {
                        List {
                            releaseRows(byDay: days, now: now, tabletAgendaPreviewID: entry?.id)
                        }
                        .listStyle(.insetGrouped)
                        if let entry {
                            tabletAgendaPreview(entry, now: now)
                                .frame(width: max(minimumPreviewWidth, availableWidth * 0.44))
                        }
                    }
                    .padding(.trailing, CatalogLayout.inset)
                }
                .padding(.top, 12)
            } else {
                releaseList(now: now)
            }
        }
    }

    private func tabletAgendaEntry(byDay: [Date: [ReleaseCalendarEntry]], now: Date) -> ReleaseCalendarEntry? {
        guard !waitingForReleases, !waitingForProgress, error == nil else { return nil }
        let ordered = agendaDays(byDay: byDay, now: now).flatMap { day in
            agendaPeriod.orderedEntries(byDay[day] ?? [])
        }
        return ordered.first(where: { $0.id == tabletAgendaSelection }) ?? ordered.first
    }

    private func tabletAgendaPreview(_ entry: ReleaseCalendarEntry, now: Date) -> some View {
        let presentation = entry.presentation(hidingSpoilers: hidesSpoilers(entry))
        let status = entry.availability(at: now, calendar: calendar)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let image = presentation.imageURL {
                    ReleaseCalendarArtworkView(url: image, width: 96, height: 128)
                }
                Text(entry.title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                if let subtitle = presentation.subtitle { Text(subtitle).font(.headline) }
                LabeledContent(entry.release.title) {
                    Text(entry.date, format: entry.hasTime ? .dateTime.month().day().hour().minute() : .dateTime.month().day())
                }
                LabeledContent("Status", value: status.title)
                if let overview = presentation.overview { Text(overview).foregroundStyle(.secondary) }
                Button("Details", systemImage: "info.circle") {
                    presentTabletRelease(entry, presentation: presentation)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(.regularMaterial, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendar.agenda.preview")
    }

    private func presentTabletRelease(_ entry: ReleaseCalendarEntry, presentation: ReleaseCalendarPresentation) {
        tabletRelease = TabletRelease(entry: entry, presentation: presentation)
    }

    private func tabletMonth(now: Date) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let paneSpacing: CGFloat = 24
            let minimumReleaseWidth: CGFloat = 272
            let minimumGridWidth: CGFloat = 7 * 64 + 6 * 4
            let minimumLayoutWidth = minimumGridWidth + paneSpacing + minimumReleaseWidth + 2 * CatalogLayout.inset
            if width >= minimumLayoutWidth, width >= geometry.size.height {
                let days = byDay
                HStack(alignment: .top, spacing: paneSpacing) {
                    ScrollView {
                        VStack(spacing: 12) {
                            monthControls
                            monthGridWithAccessibility(byDay: days, now: now)
                        }
                        .padding(.vertical, 12)
                    }
                    List {
                        releaseRows(byDay: days, now: now)
                    }
                    .listStyle(.insetGrouped)
                    .frame(width: min(388, max(minimumReleaseWidth, width * 0.31)))
                }
                .padding(.horizontal, CatalogLayout.inset)
            } else {
                releaseList(now: now)
            }
        }
    }

    private func monthGridWithAccessibility(byDay: [Date: [ReleaseCalendarEntry]], now: Date) -> some View {
        monthGrid(byDay: byDay, now: now)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("calendar.month.grid")
    }
    #endif

    private func releaseList(now: Date) -> some View {
        let byDay = byDay
        return List {
            if showsAgendaPeriods {
                agendaControls
            } else if display != .countdown {
                monthNavigation(byDay: byDay, now: now)
            }
            releaseRows(byDay: byDay, now: now)
        }
    }

    private var waitingForReleases: Bool {
        #if os(iOS)
        if usesTabletAgendaLayout && loadedAgendaQuery != query && error == nil { return true }
        #endif
        return loading
    }

    @ViewBuilder
    private func releaseRows(byDay: [Date: [ReleaseCalendarEntry]], now: Date,
                             tabletAgendaPreviewID: String? = nil) -> some View {
        if waitingForReleases {
            ProgressView("Loading Releases")
        } else if let error {
            ContentUnavailableView {
                Label("Calendar Unavailable", systemImage: "calendar.badge.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { retry += 1 }
            }
        } else if waitingForProgress {
            ProgressView("Loading Watch Progress")
        } else if display == .countdown {
            countdownSections(now: now)
        } else {
            agendaSections(byDay: byDay, now: now, tabletAgendaPreviewID: tabletAgendaPreviewID)
        }
    }

    @ViewBuilder
    private var agendaControls: some View {
        #if os(tvOS)
        HStack(spacing: 32) {
            agendaPicker
            if !opensFullMonth {
                Button {
                    tvAgendaDestination = .fullCalendar
                } label: {
                    Label("Full calendar", systemImage: "calendar")
                }
                .buttonStyle(.bordered)
                .focused($tvAgendaFocus, equals: .fullCalendar)
                .accessibilityIdentifier("calendar.agenda.full")
            }
        }
        .focusSection()
        #else
        agendaPicker
        #endif
    }

    #if os(tvOS)
    private func closeTVAgendaDestination() {
        guard let destination = tvAgendaDestination else { return }
        tvAgendaDestination = nil
        restoreTVAgendaFocus(destination.focus)
    }

    private func restoreTVAgendaFocus(_ focus: TVAgendaFocus) {
        let origin = query
        let period = agendaPeriod
        tvAgendaFocus = nil
        Task { @MainActor in
            await Task.yield()
            guard tvAgendaDestination == nil, query == origin, agendaPeriod == period, showsAgendaPeriods else { return }
            if case .release(let releaseID) = focus,
               !visibleEntries.contains(where: { $0.id == releaseID }) { return }
            tvAgendaFocus = focus
        }
    }

    private func tvAgendaSeriesID(_ entry: ReleaseCalendarEntry) -> String? {
        let owner = client.server.session
        guard showsAgendaPeriods, tvAgendaDetails != nil, agendaAccounts?.active == owner,
              agendaKidsMode.allows(.calendar), entry.isEpisode, let parentID = entry.itemID,
              !parentID.isEmpty, parentID == parentID.trimmingCharacters(in: .whitespacesAndNewlines),
              parentID != entry.playableID else { return nil }
        return parentID
    }

    private func openTVAgendaSeries(_ entry: ReleaseCalendarEntry, parentID: String) {
        guard !openingTVAgendaSeries, tvAgendaDestination == nil, let profile = agendaAccounts?.activeProfileRevision
        else { return }
        let origin = query
        let period = agendaPeriod
        func isCurrent() -> Bool {
            agendaAccounts?.activeProfileRevision == profile && query == origin && agendaPeriod == period
                && tvAgendaDestination == nil && (tvAgendaFocus == nil || tvAgendaFocus == .release(entry.id))
                && visibleEntries.contains { $0.id == entry.id && tvAgendaSeriesID($0) == parentID }
        }
        guard isCurrent() else { return }
        tvAgendaSeriesFailure = nil
        openingTVAgendaSeries = true
        Task {
            defer { openingTVAgendaSeries = false }
            do {
                let series = try await client.server.item(parentID)
                try Task.checkCancellation()
                guard isCurrent() else { return }
                guard series.id == parentID, series.type == "Series", agendaKidsMode.allows(series)
                else { throw MediaServerError.invalidResponse }
                tvAgendaDestination = .series(series, releaseID: entry.id)
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                tvAgendaSeriesFailure = entry.id
            }
        }
    }
    #endif

    private var agendaPicker: some View {
        Picker("Release Period", selection: $agendaPeriod) {
            ForEach(ReleaseCalendarAgendaPeriod.allCases, id: \.self) { period in
                Text(agendaTitle(period)).tag(period)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("calendar.agenda.period")
    }

    private var monthControls: some View {
        HStack {
            Button("Previous Month", systemImage: "chevron.left") { changeMonth(by: -1) }
                .labelStyle(.iconOnly)
            Spacer()
            Text(month, format: .dateTime.month(.wide).year())
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Next Month", systemImage: "chevron.right") { changeMonth(by: 1) }
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
    }

    private func monthNavigation(byDay: [Date: [ReleaseCalendarEntry]], now: Date) -> some View {
        Section {
            monthControls
            if showingMonth {
                #if os(iOS)
                if usesTabletMonthLayout {
                    monthGridWithAccessibility(byDay: byDay, now: now)
                } else {
                    monthGrid(byDay: byDay, now: now)
                }
                #else
                monthGrid(byDay: byDay, now: now)
                #endif
            }
        }
    }

    @ViewBuilder
    private func agendaSections(byDay: [Date: [ReleaseCalendarEntry]], now: Date,
                                 tabletAgendaPreviewID: String?) -> some View {
        let days = agendaDays(byDay: byDay, now: now)
        if days.isEmpty || days.allSatisfy({ byDay[$0]?.isEmpty ?? true }) {
            if showsAgendaPeriods {
                let title = agendaPeriod == .upcoming ? LocalizedStringKey("Nothing coming up") :
                    LocalizedStringKey("Nothing aired recently")
                ContentUnavailableView(title, systemImage: "calendar")
            } else {
                ContentUnavailableView("No Releases", systemImage: "calendar",
                                       description: Text("Choose another day or adjust the filters."))
            }
        } else {
            ForEach(days, id: \.self) { day in
                let entries = byDay[day] ?? []
                Section(day.formatted(.dateTime.weekday(.wide).month().day())) {
                    ForEach(showsAgendaPeriods ? agendaPeriod.orderedEntries(entries) : entries) {
                        releaseLink($0, now: now, tabletAgendaPreviewID: tabletAgendaPreviewID)
                    }
                }
            }
        }
    }

    private func agendaTitle(_ period: ReleaseCalendarAgendaPeriod) -> LocalizedStringKey {
        switch period {
        case .upcoming: LocalizedStringKey("Upcoming")
        case .recent: LocalizedStringKey("Recently aired")
        }
    }

    private func agendaDays(byDay: [Date: [ReleaseCalendarEntry]], now: Date) -> [Date] {
        if showingMonth { return displayedDay.map { [$0] } ?? [] }
        if showsAgendaPeriods { return agendaPeriod.orderedDays(Array(byDay.keys), now: now, calendar: calendar) }
        return byDay.keys.sorted()
    }

    @ViewBuilder
    private func countdownSections(now: Date) -> some View {
        let countdown = ReleaseCalendarCountdown(entries: visibleEntries, now: now, calendar: calendar)
        if let featured = countdown.featured {
            Section(countdown.target == nil ? "Ready to Watch" : "Next Release") {
                if let target = countdown.target {
                    Text(countdownLabel(until: target, now: now))
                        .font(.title2.monospacedDigit().bold())
                        .accessibilityIdentifier("calendar.countdown.timer")
                }
                countdownLink(featured, slot: .featured, now: now)
                #if os(iOS)
                if countdown.target != nil, let reminder = inlineReminder(for: featured, placement: .countdown) {
                    inlineReminderButton(featured, scope: reminder.scope, isSet: reminder.isSet)
                }
                featuredCountdownActions(for: featured, counting: countdown.target != nil)
                countdownSeriesAction(for: featured)
                countdownMovieAction(for: featured)
                #endif
            }
            if !countdown.thisWeek.isEmpty {
                Section("Coming Up This Week") {
                    countdownShelf(countdown.thisWeek, slot: .upcoming, now: now)
                }
            }
            if !countdown.readyToWatch.isEmpty {
                Section("Ready to Watch") {
                    countdownShelf(countdown.readyToWatch, slot: .ready, now: now)
                }
            }
        } else {
            ContentUnavailableView("Nothing Upcoming", systemImage: "calendar")
        }
    }

    #if os(iOS)
    private func featuredActionScope(_ intent: FeaturedCountdownIntent, entry: ReleaseCalendarEntry,
                                     counting: Bool) -> FeaturedCountdownScope? {
        let session = client.server.session
        guard UIDevice.current.userInterfaceIdiom == .phone, display == .countdown, session.kind == .jellyfin,
              !session.token.isEmpty, agendaAccounts?.active == session,
              let profile = agendaAccounts?.activeProfileRevision, agendaKidsMode.allows(.calendar),
              !waitingForReleases, !waitingForProgress, error == nil else { return nil }
        let policy = ReleaseCalendarActionPolicy(entry: entry)
        let target: FeaturedCountdownScope.Target
        switch intent {
        case .play:
            guard !counting, agendaKidsMode.allows(.play), countdownPlayback?.accountID == session.accountID,
                  let id = policy.playableID, id == id.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            target = .play(id)
        case .request:
            let account = client.seerrClient.accountScope
            let state = SeerrAccountState.shared
            guard availability.supportsSeerr, agendaKidsMode.allows(.requests), !state.blocks(account),
                  let seerr = policy.seerrCandidate(hasLibraryItem: false, offersRequests: preferences.offersRequests),
                  seerr.action == .request else { return nil }
            target = .request(seerr.kind, seerr.tmdbID, state.authorizationID(for: account))
        }
        return .init(session: session, profile: profile, query: query, entriesRevision: entriesRevision,
                     releaseID: entry.id, target: target)
    }

    private func featuredActionRelease(_ scope: FeaturedCountdownScope) -> ReleaseCalendarEntry? {
        let countdown = ReleaseCalendarCountdown(entries: visibleEntries, now: .now, calendar: calendar)
        guard let featured = countdown.featured,
              featuredActionScope(scope.target.intent, entry: featured, counting: countdown.target != nil) == scope
        else { return nil }
        return featured
    }

    @ViewBuilder
    private func featuredCountdownActions(for entry: ReleaseCalendarEntry, counting: Bool) -> some View {
        if let scope = featuredActionScope(.play, entry: entry, counting: counting) {
            Button("Play", systemImage: "play.fill") { beginFeaturedAction(scope) }
                .disabled(featuredActionRequest != nil)
                .accessibilityIdentifier("calendar.countdown.play")
            if featuredActionFailure == scope {
                Text("Release Playback Unavailable")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        if let scope = featuredActionScope(.request, entry: entry, counting: counting) {
            Button("Request in Seerr", systemImage: "plus.circle") { beginFeaturedAction(scope) }
                .disabled(featuredActionRequest != nil)
                .accessibilityIdentifier("calendar.countdown.request")
            if featuredActionFailure == scope {
                Text("Request Unavailable")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("calendar.countdown.request.unavailable")
            }
        }
    }

    private func beginFeaturedAction(_ scope: FeaturedCountdownScope) {
        guard featuredActionRequest == nil, featuredActionRelease(scope) != nil else { return }
        featuredActionFailure = nil
        featuredActionRequest = scope
    }

    private func performFeaturedAction(_ scope: FeaturedCountdownScope) async {
        func current() -> Bool {
            !Task.isCancelled && featuredActionRequest == scope && featuredActionRelease(scope) != nil
        }

        defer { if featuredActionRequest == scope { featuredActionRequest = nil } }
        guard current() else { return }
        do {
            switch scope.target {
            case .play(let id):
                let item = try await client.server.item(id)
                guard current(), let entry = featuredActionRelease(scope) else { return }
                guard ReleaseCalendarActionPolicy(entry: entry).canPlay(item, kidsMode: agendaKidsMode) else {
                    throw MediaServerError.invalidResponse
                }
                if entry.isEpisode {
                    guard entry.itemID.map({ item.seriesID == $0 }) != false,
                          entry.season.map({ item.parentIndexNumber == $0 }) != false,
                          entry.episode.map({ item.indexNumber == $0 }) != false else {
                        throw MediaServerError.invalidResponse
                    }
                } else if !matchesCountdownMovie(item, id: id, release: entry) {
                    throw MediaServerError.invalidResponse
                }
                countdownPlayback?.play(item)
            case .request(let kind, let tmdbID, _):
                let seerr = client.seerrClient
                guard let viewer = try await seerr.confirmedJellyfinSeerrUser(isCurrent: current), current(),
                      SeerrRequestQuality.allCases.contains(where: { viewer.canRequest(kind, quality: $0) }) else {
                    throw MediaServerError.invalidResponse
                }
                let detail = try await seerr.send(.detail(kind: kind, id: tmdbID), as: SeerrTitleDetails.self)
                guard current() else { return }
                guard matchesFeaturedRequest(detail.title, kind: kind, tmdbID: tmdbID) else {
                    throw MediaServerError.invalidResponse
                }
                featuredRequestDestination = .init(scope: scope, title: detail.title, viewer: viewer)
            }
        } catch {
            if current() { featuredActionFailure = scope }
        }
    }

    private func matchesFeaturedRequest(_ title: SeerrTitle, kind: SeerrKind, tmdbID: Int) -> Bool {
        guard title.kind == kind, title.tmdbID == tmdbID, title.isVisibleInSeerrDiscovery else { return false }
        return kind == .tv || (title.canRequest && title.mediaInfo?.jellyfinMediaId?.isEmpty != false)
    }

    private func countdownSeriesScope(for entry: ReleaseCalendarEntry) -> CountdownSeriesScope? {
        let session = client.server.session
        guard UIDevice.current.userInterfaceIdiom == .phone, display == .countdown, session.kind == .jellyfin,
              countdownSeriesDetails != nil, agendaAccounts?.active == session,
              let profile = agendaAccounts?.activeProfileRevision, agendaKidsMode.allows(.calendar),
              !waitingForReleases, !waitingForProgress, error == nil, entry.isEpisode,
              let parentID = entry.itemID, !parentID.isEmpty, parentID != entry.playableID,
              parentID == parentID.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return .init(session: session, profile: profile, query: query, entriesRevision: entriesRevision,
                     releaseID: entry.id, parentID: parentID)
    }

    @ViewBuilder
    private func countdownSeriesAction(for entry: ReleaseCalendarEntry) -> some View {
        if let scope = countdownSeriesScope(for: entry) {
            Button("Go to Series", systemImage: "tv") {
                countdownSeriesFailure = nil
                countdownSeriesRequest = scope
            }
            .disabled(countdownSeriesRequest == scope)
            .accessibilityIdentifier("calendar.countdown.go-to-series")

            if countdownSeriesFailure == scope {
                Text("Series not found")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("calendar.countdown.series.unavailable")
            }
        }
    }

    private func openCountdownSeries(_ scope: CountdownSeriesScope) async {
        func currentRelease() -> ReleaseCalendarEntry? {
            guard !Task.isCancelled, countdownSeriesRequest == scope, countdownSeriesDestination == nil,
                  let featured = ReleaseCalendarCountdown(entries: visibleEntries, now: .now, calendar: calendar).featured,
                  countdownSeriesScope(for: featured) == scope else { return nil }
            return featured
        }

        defer { if countdownSeriesRequest == scope { countdownSeriesRequest = nil } }
        guard currentRelease() != nil else { return }
        do {
            let parent = try await client.server.item(scope.parentID)
            guard let featured = currentRelease() else { return }
            guard parent.type == "Series", ReleaseCalendarActionPolicy(entry: featured).matchesLibraryItem(parent, id: scope.parentID),
                  agendaKidsMode.allows(parent) else { throw MediaServerError.invalidResponse }
            countdownSeriesDestination = (scope, parent)
        } catch {
            if currentRelease() != nil { countdownSeriesFailure = scope }
        }
    }

    private func countdownMovieScope(for entry: ReleaseCalendarEntry) -> CountdownMovieScope? {
        let session = client.server.session
        guard UIDevice.current.userInterfaceIdiom == .phone, display == .countdown, session.kind == .jellyfin,
              agendaAccounts?.active == session, let profile = agendaAccounts?.activeProfileRevision,
              agendaKidsMode.allows(.calendar), !waitingForReleases, !waitingForProgress, error == nil,
              !entry.isEpisode else { return nil }

        let target: CountdownMovieScope.Target
        if let id = entry.itemID {
            guard countdownSeriesDetails != nil, !id.isEmpty, id == id.trimmingCharacters(in: .whitespacesAndNewlines)
            else { return nil }
            target = .local(id)
        } else {
            let account = client.seerrClient.accountScope
            let state = SeerrAccountState.shared
            guard availability.supportsSeerr, agendaKidsMode.allows(.requests), !state.blocks(account),
                  entry.playableID == nil, let tmdbID = entry.tmdbID, tmdbID > 0
            else { return nil }
            target = .seerr(tmdbID: tmdbID, authorizationID: state.authorizationID(for: account))
        }
        return .init(session: session, profile: profile, query: query, entriesRevision: entriesRevision,
                     releaseID: entry.id, target: target)
    }

    private func authorizesCountdownMovie(_ scope: CountdownMovieScope) -> Bool {
        guard agendaAccounts?.active == scope.session, agendaAccounts?.activeProfileRevision == scope.profile,
              agendaKidsMode.allows(.calendar) else { return false }
        if case .seerr(_, let authorizationID) = scope.target {
            let account = client.seerrClient.accountScope
            let state = SeerrAccountState.shared
            return availability.supportsSeerr && agendaKidsMode.allows(.requests) && !state.blocks(account) &&
                state.authorizationID(for: account) == authorizationID
        }
        return true
    }

    @ViewBuilder
    private func countdownMovieAction(for entry: ReleaseCalendarEntry) -> some View {
        if let scope = countdownMovieScope(for: entry) {
            Button("Movie Details", systemImage: "info.circle") {
                countdownMovieFailure = nil
                countdownMovieRequest = scope
            }
            .disabled(countdownMovieRequest != nil)
            .accessibilityIdentifier("calendar.countdown.movie-details")

            if countdownMovieFailure == scope {
                Text("Movie Details Unavailable")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("calendar.countdown.movie.unavailable")
            }
        }
    }

    private func openCountdownMovie(_ scope: CountdownMovieScope) async {
        func currentRelease() -> ReleaseCalendarEntry? {
            guard !Task.isCancelled, countdownMovieRequest == scope, countdownMovieDestination == nil,
                  authorizesCountdownMovie(scope),
                  let featured = ReleaseCalendarCountdown(entries: visibleEntries, now: .now, calendar: calendar).featured,
                  countdownMovieScope(for: featured) == scope else { return nil }
            return featured
        }

        defer { if countdownMovieRequest == scope { countdownMovieRequest = nil } }
        guard currentRelease() != nil else { return }
        do {
            switch scope.target {
            case .local(let id):
                let movie = try await client.server.item(id)
                guard let featured = currentRelease() else { return }
                guard matchesCountdownMovie(movie, id: id, release: featured), agendaKidsMode.allows(movie)
                else { throw MediaServerError.invalidResponse }
                countdownMovieDestination = .init(scope: scope, route: .local(movie))
            case .seerr(let tmdbID, _):
                let seerr = client.seerrClient
                guard let viewer = try await seerr.confirmedJellyfinSeerrUser(isCurrent: { currentRelease() != nil }),
                      currentRelease() != nil else { throw MediaServerError.invalidResponse }
                let detail = try await seerr.send(.detail(kind: .movie, id: tmdbID), as: SeerrTitleDetails.self)
                guard currentRelease() != nil else { return }
                guard matchesUnlinkedCountdownMovie(detail.title, tmdbID: tmdbID)
                else { throw MediaServerError.invalidResponse }
                countdownMovieDestination = .init(scope: scope, route: .seerr(detail.title, viewer))
            }
        } catch {
            if currentRelease() != nil { countdownMovieFailure = scope }
        }
    }

    private func matchesCountdownMovie(_ movie: MediaItem, id: String, release: ReleaseCalendarEntry) -> Bool {
        guard movie.type == "Movie", ReleaseCalendarActionPolicy(entry: release).matchesLibraryItem(movie, id: id)
        else { return false }
        let identifiers = movie.providerIDs ?? [:]
        if let tmdbID = release.tmdbID {
            let tmdb = identifiers.filter { $0.key.caseInsensitiveCompare("Tmdb") == .orderedSame }.values
            if !tmdb.isEmpty && (tmdb.count != 1 || tmdb.first.flatMap { Int($0) } != tmdbID) { return false }
        }
        if let imdbID = release.imdbID, !imdbID.isEmpty {
            let imdb = identifiers.filter { $0.key.caseInsensitiveCompare("Imdb") == .orderedSame }.values
            if !imdb.isEmpty && (imdb.count != 1 || imdb.first?.caseInsensitiveCompare(imdbID) != .orderedSame) { return false }
        }
        return true
    }

    private func matchesUnlinkedCountdownMovie(_ title: SeerrTitle, tmdbID: Int) -> Bool {
        title.kind == .movie && title.tmdbID == tmdbID && title.isVisibleInSeerrDiscovery &&
            title.mediaInfo?.jellyfinMediaId?.isEmpty != false
    }
    #endif

    private func countdownLabel(until target: Date, now: Date) -> String {
        let remaining = target.timeIntervalSince(now)
        if remaining < 60 { return "Under 1 min" }
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = .dropAll
        return formatter.string(from: now, to: target) ?? target.formatted(.relative(presentation: .named))
    }

    @ViewBuilder
    private func releaseLink(_ entry: ReleaseCalendarEntry, now: Date, tabletAgendaPreviewID: String?) -> some View {
        let presentation = entry.presentation(hidingSpoilers: hidesSpoilers(entry))
        #if os(tvOS)
        if showsAgendaPeriods {
            Button {
                tvAgendaDestination = .release(entry, presentation)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    releaseRow(entry, presentation: presentation, now: now)
                    if tvAgendaSeriesFailure == entry.id {
                        Text("Series not found")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("calendar.agenda.series.unavailable")
                    }
                }
            }
            .focused($tvAgendaFocus, equals: .release(entry.id))
            .accessibilityIdentifier("calendar.release.\(entry.id)")
            .contextMenu {
                if let parentID = tvAgendaSeriesID(entry) {
                    Button("Go to Series", systemImage: "tv") {
                        openTVAgendaSeries(entry, parentID: parentID)
                    }
                    .disabled(openingTVAgendaSeries)
                }
            }
        } else {
            ordinaryReleaseLink(entry, presentation: presentation, now: now)
        }
        #elseif os(iOS)
        if usesTabletMonthLayout || usesTabletAgendaLayout {
            let isPreviewed = entry.id == tabletAgendaPreviewID
            let row = Button {
                if usesTabletAgendaLayout {
                    tabletAgendaSelection = entry.id
                    if tabletAgendaPreviewID != nil && !isPreviewed { return }
                }
                presentTabletRelease(entry, presentation: presentation)
            } label: {
                releaseRow(entry, presentation: presentation, now: now)
            }
            .accessibilityIdentifier("calendar.release.\(entry.id)")
            .accessibilityAddTraits(isPreviewed ? .isSelected : [])

            Group {
                if let reminder = inlineReminder(for: entry, placement: .agenda(agendaPeriod)) {
                    agendaRowWithReminder(entry, reminder: reminder) {
                        row.buttonStyle(.plain)
                    }
                } else {
                    row
                }
            }
            .listRowBackground(isPreviewed ? Color.accentColor.opacity(0.12) : nil)
        } else if let reminder = inlineReminder(for: entry, placement: .agenda(agendaPeriod)) {
            agendaRowWithReminder(entry, reminder: reminder) {
                ordinaryReleaseLink(entry, presentation: presentation, now: now)
            }
        } else {
            ordinaryReleaseLink(entry, presentation: presentation, now: now)
        }
        #else
        ordinaryReleaseLink(entry, presentation: presentation, now: now)
        #endif
    }

    private func ordinaryReleaseLink(_ entry: ReleaseCalendarEntry, presentation: ReleaseCalendarPresentation,
                                     now: Date) -> some View {
        NavigationLink {
            releaseDetails(entry, presentation: presentation)
        } label: {
            releaseRow(entry, presentation: presentation, now: now)
        }
        .accessibilityIdentifier("calendar.release.\(entry.id)")
    }

    #if os(iOS)
    private func authorizesInlineReminder(_ scope: InlineReminderScope, entry: ReleaseCalendarEntry) -> Bool {
        guard inlineReminderViewer == scope.viewer, query == scope.query, entriesRevision == scope.entriesRevision,
              entry.id == scope.releaseID, entry.playableID == nil, entry.reminderKey == scope.key else { return false }
        switch scope.placement {
        case .agenda(let period):
            let day = calendar.startOfDay(for: entry.date)
            return showsAgendaPeriods && agendaPeriod == period
                && !period.orderedDays([day], now: .now, calendar: calendar).isEmpty
                && visibleEntries.contains { $0.id == entry.id && $0.playableID == nil && $0.reminderKey == scope.key }
        case .countdown:
            guard let featured = featuredCountdownReminderEntry else { return false }
            return featured.id == entry.id && featured.reminderKey == scope.key
        }
    }

    private func inlineReminder(for entry: ReleaseCalendarEntry, placement: InlineReminderPlacement)
        -> (scope: InlineReminderScope, isSet: Bool)? {
        guard let viewer = inlineReminderViewer, let snapshot = inlineReminderSnapshot, snapshot.viewer == viewer,
              entry.playableID == nil, let key = entry.reminderKey else { return nil }
        switch placement {
        case .agenda:
            guard showsAgendaPeriods else { return nil }
        case .countdown:
            guard showsInlineCountdownReminders else { return nil }
        }
        let scope = InlineReminderScope(viewer: viewer, placement: placement, query: query,
                                        entriesRevision: entriesRevision, releaseID: entry.id, key: key)
        return (scope, snapshot.keys.contains(key))
    }

    private func agendaRowWithReminder<Row: View>(_ entry: ReleaseCalendarEntry,
                                                   reminder: (scope: InlineReminderScope, isSet: Bool),
                                                   @ViewBuilder row: () -> Row) -> some View {
        HStack(spacing: 8) {
            row()
                .frame(maxWidth: .infinity, alignment: .leading)
            inlineReminderButton(entry, scope: reminder.scope, isSet: reminder.isSet)
        }
    }

    private func inlineReminderButton(_ entry: ReleaseCalendarEntry, scope: InlineReminderScope, isSet: Bool) -> some View {
        let title = isSet ? LocalizedStringKey("Remove Reminder") : LocalizedStringKey("Remind me")
        let symbol = isSet ? "bell.fill" : "bell"
        return Button {
            guard inlineReminderMutation == nil else { return }
            inlineReminderMutation = Task {
                await setInlineReminder(!isSet, entry: entry, scope: scope)
                inlineReminderMutation = nil
            }
        } label: {
            if scope.placement == .countdown {
                Label(title, systemImage: symbol)
            } else {
                Label(title, systemImage: symbol)
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
        .buttonStyle(.borderless)
        .disabled(inlineReminderMutation != nil)
        .accessibilityIdentifier(scope.placement.accessibilityPrefix + entry.id)
    }

    private func loadInlineReminders() async {
        guard let viewer = inlineReminderReadViewer else {
            if inlineReminderSnapshot?.viewer != inlineReminderViewer { inlineReminderSnapshot = nil }
            return
        }
        guard inlineReminderMutation == nil else { return }
        let read = UUID()
        inlineReminderRead = read
        let keys = try? await client.reminderKeys()
        guard !Task.isCancelled, inlineReminderRead == read, inlineReminderReadViewer == viewer else { return }
        inlineReminderSnapshot = keys.map { (viewer, $0) }
    }

    private func setInlineReminder(_ enabled: Bool, entry: ReleaseCalendarEntry, scope: InlineReminderScope) async {
        guard !Task.isCancelled, inlineReminderSnapshot?.viewer == scope.viewer,
              authorizesInlineReminder(scope, entry: entry) else { return }
        inlineReminderRead = nil
        do {
            var keys = try await client.reminderKeys()
            guard !Task.isCancelled, authorizesInlineReminder(scope, entry: entry) else { return }
            if keys.contains(scope.key) != enabled {
                // A lost acknowledgement may follow an accepted change. Confirm it before presenting state.
                try? await client.setReminder(enabled, entry: entry)
                guard !Task.isCancelled, inlineReminderViewer == scope.viewer else { return }
                keys = try await client.reminderKeys()
            }
            guard !Task.isCancelled, inlineReminderViewer == scope.viewer else { return }
            inlineReminderSnapshot = (scope.viewer, keys)
            if authorizesInlineReminder(scope, entry: entry) {
                showsInlineReminderError = keys.contains(scope.key) != enabled
            }
        } catch {
            guard !Task.isCancelled, authorizesInlineReminder(scope, entry: entry) else { return }
            inlineReminderSnapshot = nil
            showsInlineReminderError = true
        }
    }
    #endif

    private func releaseDetails(_ entry: ReleaseCalendarEntry, presentation: ReleaseCalendarPresentation,
                                close: (() -> Void)? = nil) -> some View {
        ReleaseEntryView(client: client, entry: entry, presentation: presentation,
                         supportsReminders: availability.supportsReminders,
                         playWhenAvailable: preferences.selectionAction == .play, closeTVAgendaDetail: close)
    }

    private func hidesSpoilers(_ entry: ReleaseCalendarEntry) -> Bool {
        ReleaseCalendarFilter(spoilerSafe: viewPreferences.spoilerSafe).hidesSpoilers(entry, progress: progress)
    }

    private func countdownShelf(_ entries: [ReleaseCalendarEntry], slot: ReleaseCalendarArtworkSlot, now: Date) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                ForEach(entries) { entry in
                    countdownLink(entry, slot: slot, now: now)
                    #if os(tvOS)
                        .buttonStyle(.card)
                    #else
                        .buttonStyle(.plain)
                    #endif
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private func countdownLink(_ entry: ReleaseCalendarEntry, slot: ReleaseCalendarArtworkSlot, now: Date) -> some View {
        let options = preferences
        let hidesSpoilers = hidesSpoilers(entry)
        let presentation = entry.presentation(hidingSpoilers: hidesSpoilers)
        let artwork = entry.countdownArtwork(options.countdownArtwork, slot: slot, hidingSpoilers: hidesSpoilers)
        let status = entry.availability(at: now, calendar: calendar)
        let tone = options.colorMode.tone(release: entry.release, availability: status)
        let posterWidth = CatalogLayout.posterWidth(sizeClass)
        let width = artwork.style == .poster ? posterWidth : posterWidth * 1.75

        return NavigationLink {
            releaseDetails(entry, presentation: presentation)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                if slot == .featured {
                    if let url = artwork.url {
                        Color.clear
                            .aspectRatio(artwork.style.aspectRatio, contentMode: .fit)
                            .overlay { ReleaseCalendarArtworkView(url: url) }
                    }
                } else {
                    ReleaseCalendarArtworkView(url: artwork.url, width: width, height: width / artwork.style.aspectRatio,
                                               symbol: entry.isEpisode ? "tv" : "film")
                }
                Text(entry.title)
                    .font(slot == .featured ? .title2.bold() : .headline)
                    .lineLimit(slot == .featured ? 2 : 1)
                HStack(spacing: 5) {
                    tone.marker
                    Text(status.title)
                    if let badge = options.badge(for: entry) { Text(badge) }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                if let subtitle = presentation.subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: slot == .featured ? nil : width, alignment: .leading)
            .contentShape(.rect)
        }
        .accessibilityIdentifier("calendar.release.\(entry.id)")
    }

    private struct Query: Equatable {
        let window: ReleaseCalendarWindow
        let unmonitored: Bool
        let retry: Int
        let agendaOwner: ServerSession?
    }

    private struct ProgressQuery: Equatable {
        let enabled: Bool
        let revision: Int
    }

    private func monthGrid(byDay: [Date: [ReleaseCalendarEntry]], now: Date) -> some View {
        let calendar = calendar
        let window = window
        let selected = displayedDay
        let preferences = preferences
        let start = window.interval.start
        let leading = ReleaseCalendarWeekStart.leadingDays(before: start, in: calendar)
        let days = calendar.range(of: .day, in: .month, for: start) ?? 1..<1
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: 7)
        return LazyVGrid(columns: columns, spacing: 7) {
            ForEach(0..<7, id: \.self) { index in
                let weekday = (index + calendar.firstWeekday - 1) % 7
                Text(calendar.veryShortStandaloneWeekdaySymbols[weekday])
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(calendar.standaloneWeekdaySymbols[weekday])
                    .accessibilityIdentifier("calendar.weekday.\(index)")
            }
            ForEach(0..<leading, id: \.self) { _ in Color.clear.frame(height: 1) }
            ForEach(days, id: \.self) { day in
                let date = window.addingDays(day - 1, to: start)
                let dayEntries = byDay[date] ?? []
                let count = dayEntries.count
                let hasPremiere = preferences.hasPremiere(in: dayEntries)
                Button {
                    selectedDay = date
                } label: {
                    VStack(spacing: 2) {
                        Text(day.formatted())
                        if hasPremiere { Text("New").font(.caption2).foregroundStyle(.tint) }
                        if !dayEntries.isEmpty {
                            HStack(spacing: 3) {
                                ForEach(dayEntries.prefix(3)) { entry in
                                    let availability = entry.availability(at: now, calendar: calendar)
                                    preferences.colorMode.tone(release: entry.release, availability: availability).marker
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .tint(date == selected ? .accentColor : count > 0 ? .secondary : nil)
                .accessibilityLabel(Text(date, format: .dateTime.weekday().month().day()))
                .accessibilityValue(hasPremiere ? Text("\(count) releases, new premiere") : Text("\(count) releases"))
                .accessibilityAddTraits(date == selected ? .isSelected : [])
                #if os(iOS)
                .accessibilityIdentifier("calendar.month.day.\(day)")
                #endif
            }
        }
    }

    private func releaseRow(_ entry: ReleaseCalendarEntry, presentation: ReleaseCalendarPresentation, now: Date) -> some View {
        let status = entry.availability(at: now, calendar: calendar)
        let options = preferences
        return HStack(spacing: 12) {
            if let image = presentation.imageURL {
                ReleaseCalendarArtworkView(url: image, width: 42, height: 58)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.title).font(.headline)
                if let subtitle = presentation.subtitle { Text(subtitle) }
                HStack {
                    options.colorMode.tone(release: entry.release, availability: status).marker
                    Text(entry.release.title)
                    if entry.hasTime { Text(entry.date, format: .dateTime.hour().minute()) }
                    if let badge = options.badge(for: entry) { Text(badge) }
                    Text(status.title)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func changeMonth(by value: Int) {
        guard let next = calendar.date(byAdding: .month, value: value, to: window.interval.start) else { return }
        month = next
        selectedDay = nil
    }

    private func binding<Value: Hashable>(_ value: Value, through values: Binding<Set<Value>>) -> Binding<Bool> {
        Binding(get: { values.wrappedValue.contains(value) }, set: { isOn in
            if isOn { values.wrappedValue.insert(value) } else { values.wrappedValue.remove(value) }
        })
    }

    private func load(force: Bool = false) async {
        let query = query
        guard force || loadedAgendaQuery != query else { return }
        loadedAgendaQuery = nil
        let request = UUID()
        loadRequest = request
        loading = true
        error = nil
        defer { if loadRequest == request, !Task.isCancelled { loading = false } }
        do {
            let result = try await client.load(window: query.window, includeUnmonitored: query.unmonitored)
            try Task.checkCancellation()
            guard loadRequest == request, query.agendaOwner == nil || query == self.query else { return }
            entries = result
            entriesRevision += 1
            if query.agendaOwner != nil { loadedAgendaQuery = query }
        } catch where !Task.isCancelled && loadRequest == request {
            self.error = error.localizedDescription
        } catch {}
    }

    private func loadProgress() async {
        let query = progressQuery
        guard query.enabled else { return }
        let progress = await client.seriesProgress(for: entries)
        guard !Task.isCancelled, query == progressQuery else { return }
        self.progress = progress
        completedProgressRevision = query.revision
    }
}

struct ReleaseEntryView: View {
    let client: ReleaseCalendarClient
    let entry: ReleaseCalendarEntry
    let presentation: ReleaseCalendarPresentation
    let supportsReminders: Bool
    var playWhenAvailable = false
    var closeTVAgendaDetail: (() -> Void)? = nil

    @Environment(\.calendar) private var calendar
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(\.releaseCalendarPlayback) private var playback
    @Environment(\.catalogDetailDestination) private var details
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var preferenceData = Data()
    @State private var media: MediaItem?
    @State private var seerrStatus: SeerrAccountStatus?
    @State private var startedAutomatically = false
    @State private var reminder: Bool?
    @State private var saving = false
    @State private var message: String?

    private var accountID: String { client.server.session.accountID }
    private var preferences: ReleaseCalendarPreferences.Options {
        ReleaseCalendarPreferences(data: preferenceData).options(accountID: accountID)
    }
    private var actions: ReleaseCalendarActionPolicy { .init(entry: entry) }
    private var allowsActions: Bool { kidsModePolicy.allows(.calendar) }
    private var allowsReminder: Bool { allowsActions && supportsReminders && preferences.offersReminders && entry.playableID == nil }
    private var canPlay: Bool {
        guard let media, playback?.accountID == accountID else { return false }
        return actions.canPlay(media, kidsMode: kidsModePolicy)
    }
    private var seerrTarget: ReleaseCalendarActionPolicy.SeerrTarget? {
        actions.seerrTarget(hasLibraryItem: media != nil, status: seerrStatus, kidsMode: kidsModePolicy,
                            offersRequests: preferences.offersRequests)
    }

    private struct ActionQuery: Equatable {
        let allowed: Bool
        let offersRequests: Bool
    }

    var body: some View {
        Form {
            #if os(tvOS)
            if let closeTVAgendaDetail {
                Button("Back", systemImage: "chevron.left", action: closeTVAgendaDetail)
                    .onExitCommand(perform: closeTVAgendaDetail)
                    .accessibilityIdentifier("calendar.agenda.details.back")
            }
            #endif
            Section {
                if let image = presentation.imageURL {
                    ReleaseCalendarArtworkView(url: image, width: 112, height: 152)
                }
                if let subtitle = presentation.subtitle { Text(subtitle).font(.headline) }
                if let season = entry.season, let episode = entry.episode {
                    LabeledContent("Episode", value: "S\(season) E\(episode)")
                }
                LabeledContent(entry.release.title) {
                    Text(entry.date, format: entry.hasTime ? .dateTime.month().day().hour().minute() : .dateTime.month().day())
                }
                LabeledContent("Status") {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(entry.availability(at: context.date, calendar: calendar).title)
                    }
                }
                if let badge = preferences.badge(for: entry) { Text(badge) }
                if let overview = presentation.overview { Text(overview) }
            }
            if canPlay {
                Button("Play", systemImage: "play.fill", action: play)
                    .accessibilityIdentifier("calendar.action.play")
            }
            if allowsActions, let media, details != nil {
                CatalogMediaDetailLink(item: media) {
                    Label("Open Details", systemImage: "info.circle")
                }
                .accessibilityIdentifier("calendar.action.details")
            }
            if let seerrTarget {
                NavigationLink {
                    SeerrTitleView(client: client.seerrClient,
                                   initial: SeerrTitle(tmdbID: seerrTarget.tmdbID, kind: seerrTarget.kind, name: entry.title))
                } label: {
                    if seerrTarget.action == .request {
                        Label("Request in Seerr", systemImage: "plus.circle")
                    } else {
                        Label("View in Seerr", systemImage: "sparkle.magnifyingglass")
                    }
                }
                .accessibilityIdentifier(seerrTarget.action == .request ? "calendar.action.seerr-request" : "calendar.action.seerr-details")
            }
            if allowsReminder, let reminder {
                Button(reminder ? "Remove Reminder" : "Remind Me", systemImage: reminder ? "bell.slash" : "bell") {
                    Task { await setReminder(!reminder) }
                }
                .disabled(saving)
            }
        }
        .navigationTitle(entry.title)
        .task(id: allowsReminder) {
            reminder = nil
            if allowsReminder, let key = entry.reminderKey,
               let reminders = try? await client.reminderKeys(), !Task.isCancelled, allowsReminder {
                reminder = reminders.contains(key)
            }
        }
        .task(id: ActionQuery(allowed: allowsActions, offersRequests: preferences.offersRequests)) {
            await loadActions()
        }
        .alert("Release Reminder", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func play() {
        guard canPlay, let media else { return }
        playback?.play(media)
    }

    private func loadActions() async {
        guard allowsActions else { return }
        let resolved = await libraryItem()
        guard !Task.isCancelled else { return }
        media = resolved
        if playWhenAvailable, !startedAutomatically, canPlay {
            startedAutomatically = true
            play()
        }
        if kidsModePolicy.allows(.requests),
           actions.seerrCandidate(hasLibraryItem: media != nil, offersRequests: preferences.offersRequests) != nil {
            let status = try? await client.seerrClient.establishAccount()
            guard !Task.isCancelled else { return }
            seerrStatus = status
        }
    }

    private func libraryItem() async -> MediaItem? {
        for id in actions.libraryIDs {
            guard !Task.isCancelled else { return nil }
            if let item = try? await client.server.item(id), actions.matchesLibraryItem(item, id: id) {
                if id == actions.playableID, !actions.canPlay(item, kidsMode: kidsModePolicy), actions.libraryIDs.count > 1 {
                    continue
                }
                return item
            }
        }
        return nil
    }

    private func setReminder(_ enabled: Bool) async {
        guard allowsReminder, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await client.setReminder(enabled, entry: entry)
            reminder = enabled
        } catch { message = error.localizedDescription }
    }
}

struct ReleaseCalendarPlayback {
    let accountID: String
    let play: @MainActor (MediaItem) -> Void
}

extension EnvironmentValues {
    @Entry var releaseCalendarPlayback: ReleaseCalendarPlayback? = nil
    @Entry var releaseCalendarAgendaAccounts: Accounts? = nil
}

struct ReleaseCalendarArtworkView: View {
    let url: URL?
    var width: CGFloat?
    var height: CGFloat?
    var symbol = "film"

    var body: some View {
        GeometryReader { geometry in
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: symbol)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(width: width, height: height)
        .background(.quaternary)
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}

private extension ReleaseCalendarTone {
    var marker: some View {
        let color: Color = switch self {
        case .accent: .accentColor
        case .movie: Color(red: 242 / 255, green: 169 / 255, blue: 59 / 255)
        case .ready: Color(red: 91 / 255, green: 196 / 255, blue: 106 / 255)
        case .missing: Color(red: 224 / 255, green: 161 / 255, blue: 90 / 255)
        }
        return Circle()
            .fill(color)
            .frame(width: 6, height: 6)
            .accessibilityHidden(true)
    }
}
