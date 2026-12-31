import SwiftUI

struct ReleaseCalendarSettingsView: View {
    let accountID: String
    var seerrClient: SeerrClient? = nil
    var supportsReminders = false
    var calendarLibrarySession: ServerSession?
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var allowsSeerrRequests = false
    @State private var loadedLibraries: (owner: ServerSession, choices: [MediaItem])?
    @AppStorage("calendarDisplay") private var legacyDisplay = ReleaseCalendarDisplay.agenda
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var preferenceData = Data()
    #if os(iOS)
    @Environment(\.releaseCalendarAgendaAccounts) private var calendarAccounts
    @AppStorage("calendarMoonbasePendingByAccount") private var calendarPendingData = Data()
    @AppStorage(HomeLayout.storageKey) private var homeLayoutData = Data()
    @State private var calendarSyncCapability: CalendarSyncOwner?
    @State private var calendarSyncWork: CalendarSyncWork?
    @State private var calendarSyncOutcome: CalendarSyncOutcome?
    @State private var calendarSyncGroup = MoonbaseCalendarFilters.Group.filters
    @State private var showsUpcomingMerge = false
    @State private var calendarPublishReview: CalendarPublishReview?
    #endif

    private var libraryScope: ServerSession? {
        guard let calendarLibrarySession, calendarLibrarySession.accountID == accountID,
              ReleaseCalendarLibrarySelection.supports(calendarLibrarySession.kind) else { return nil }
        return calendarLibrarySession
    }

    private var display: ReleaseCalendarDisplay {
        guard let session = calendarLibrarySession, ReleaseCalendarViewPreferences.applies(to: session) else {
            return legacyDisplay
        }
        #if os(iOS)
        if calendarAccounts?.active == session, session.accountID == accountID {
            return ReleaseCalendarPreferences(data: preferenceData).options(accountID: accountID).viewPreferences?.display ?? .agenda
        }
        #endif
        return .agenda
    }

    var body: some View {
        Form {
            Section("Navigation") {
                Toggle("Show Calendar in Navigation", isOn: preference(\.showsNavigation))
                    .accessibilityIdentifier("calendar.preferences.navigation")
            }
            Section("Display") {
                #if os(iOS)
                if let owner = calendarSyncOwner {
                    Picker("Calendar Layout", selection: Binding(get: { display }, set: { choice in
                        guard calendarSyncOwner == owner else { return }
                        var saved = ReleaseCalendarPreferences(data: preferenceData)
                        var current = saved.options(accountID: accountID)
                        var values = current.viewPreferences ?? .init()
                        values.display = choice
                        current.viewPreferences = values
                        saved.save(current, accountID: accountID)
                        preferenceData = saved.data
                    })) {
                        ForEach(ReleaseCalendarDisplay.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("calendar.preferences.preferred-layout")
                }
                #endif
                Picker("Week Starts On", selection: preference(\.weekStart)) {
                    ForEach(ReleaseCalendarWeekStart.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("calendar.preferences.week")
                Toggle("Show Episode Badges", isOn: preference(\.showsBadges))
                    .accessibilityIdentifier("calendar.preferences.badges")
                Picker("Color By", selection: preference(\.colorMode)) {
                    Text("Release Type").tag(ReleaseCalendarColorMode.type)
                    Text("Status").tag(ReleaseCalendarColorMode.status)
                }
                .accessibilityIdentifier("calendar.preferences.color")
                #if os(iOS)
                if let owner = calendarSyncOwner, let legacy = previousCalendarViews,
                   ReleaseCalendarPreferences(data: preferenceData).options(accountID: accountID).viewPreferences == nil {
                    Button("Use Previous Calendar Views on This Device", systemImage: "arrow.clockwise") {
                        guard calendarSyncOwner == owner else { return }
                        var saved = ReleaseCalendarPreferences(data: preferenceData)
                        if saved.adoptLegacyViewPreferences(legacy, accountID: accountID) {
                            preferenceData = saved.data
                        }
                    }
                    .accessibilityIdentifier("calendar.preferences.adopt-legacy-views")
                }
                #endif
                if display == .countdown {
                    Picker("Countdown Artwork", selection: preference(\.countdownArtwork)) {
                        Text("Poster").tag(ReleaseCalendarArtworkStyle.poster)
                        Text("Thumbnail").tag(ReleaseCalendarArtworkStyle.thumb)
                    }
                    .accessibilityIdentifier("calendar.preferences.artwork")
                }
            }
            Section("Release Types") {
                ReleaseCalendarSourceSettings(accountID: accountID)
                Toggle("Include Specials", isOn: preference(\.showsSpecials))
            }
            if let loadedLibraries, loadedLibraries.owner == libraryScope, !loadedLibraries.choices.isEmpty {
                Section {
                    NavigationLink {
                        Form {
                            ReleaseCalendarLibrarySelection(accountID: accountID, libraries: loadedLibraries.choices)
                        }
                        .navigationTitle("Libraries")
                    } label: {
                        let count = preference(\.libraryIDs).wrappedValue.count
                        LabeledContent {
                            if count == 0 { Text("All Libraries") } else { Text("\(count) selected") }
                        } label: {
                            Text("Libraries")
                        }
                    }
                    .accessibilityIdentifier("calendar.preferences.libraries")
                }
            }
            #if os(iOS)
            calendarSyncControls
            upcomingMergeSettings
            #endif
            Section("Actions") {
                Picker("Selecting a Release", selection: preference(\.selectionAction)) {
                    Text("Open Details").tag(ReleaseCalendarSelectionAction.details)
                    Text("Play").tag(ReleaseCalendarSelectionAction.play)
                }
                .accessibilityIdentifier("calendar.preferences.selection")
                #if os(iOS)
                if supportsReminders && kidsModePolicy.allows(.calendar) {
                    Toggle("Reminders", isOn: preference(\.offersReminders))
                        .accessibilityIdentifier("calendar.preferences.reminders")
                }
                #endif
                if allowsSeerrRequests && kidsModePolicy.allows(.requests) {
                    Toggle("Show Seerr Request Button", isOn: preference(\.offersRequests))
                        .accessibilityIdentifier("calendar.preferences.requests")
                }
            }
        }
        .navigationTitle("Calendar Settings")
        .task(id: libraryScope) {
            loadedLibraries = nil
            guard let libraryScope,
                  let page = try? await MediaServer(session: libraryScope).page(.latestLibraries),
                  !Task.isCancelled else { return }
            loadedLibraries = (libraryScope, ReleaseCalendarLibrarySelection.eligible(page.items))
        }
        .task(id: kidsModePolicy.enabled) {
            guard kidsModePolicy.allows(.requests), let seerrClient else { return }
            let status = try? await seerrClient.establishAccount()
            guard !Task.isCancelled else { return }
            allowsSeerrRequests = status?.enabled == true && status?.authenticated == true
        }
        #if os(iOS)
        .task(id: calendarSyncOwner) {
            calendarSyncCapability = nil
            calendarSyncWork = nil
            calendarSyncOutcome = nil
            calendarPublishReview = nil
            guard let owner = calendarSyncOwner else { return }
            let client = MoonbaseCalendarFilterSync(server: MediaServer(session: owner.session))
            let supported = try? await client.supportsSync { calendarSyncOwner == owner }
            guard !Task.isCancelled, calendarSyncOwner == owner, supported == true else { return }
            calendarSyncCapability = owner
        }
        .task(id: calendarSyncWork) {
            guard let work = calendarSyncWork else { return }
            await runCalendarSync(work)
        }
        .sheet(item: $calendarPublishReview) { review in
            calendarPublishSheet(review)
        }
        #endif
    }

    private func preference<Value>(_ keyPath: WritableKeyPath<ReleaseCalendarPreferences.Options, Value>) -> Binding<Value> {
        Binding(get: { ReleaseCalendarPreferences(data: preferenceData).options(accountID: accountID)[keyPath: keyPath] },
                set: { value in
                    var preferences = ReleaseCalendarPreferences(data: preferenceData)
                    var options = preferences.options(accountID: accountID)
                    options[keyPath: keyPath] = value
                    preferences.save(options, accountID: accountID)
                    preferenceData = preferences.data
                })
    }
}

struct ReleaseCalendarLibrarySelection: View {
    let accountID: String
    let libraries: [MediaItem]
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var preferenceData = Data()

    static func supports(_ kind: ServerKind) -> Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && kind == .jellyfin
        #elseif os(tvOS)
        kind == .jellyfin
        #else
        false
        #endif
    }

    static func eligible(_ libraries: [MediaItem]) -> [MediaItem] {
        let kinds = Set(["movies", "tvshows", "mixed", ""])
        var seen = Set<String>()
        return libraries.filter {
            !($0.id.isEmpty || $0.name.isEmpty) && kinds.contains($0.collectionType?.lowercased() ?? "") && seen.insert($0.id).inserted
        }
    }

    private var selected: Set<String> {
        ReleaseCalendarPreferences(data: preferenceData).options(accountID: accountID).libraryIDs
    }

    var body: some View {
        Button {
            save([])
        } label: {
            if selected.isEmpty { Label("All Libraries", systemImage: "checkmark") } else { Text("All Libraries") }
        }
        ForEach(libraries) { library in
            Toggle(library.name, isOn: Binding(get: { selected.contains(library.id) }, set: { enabled in
                var selection = selected
                if enabled { selection.insert(library.id) } else { selection.remove(library.id) }
                save(selection)
            }))
            .accessibilityIdentifier("calendar.preferences.library.\(library.id)")
        }
    }

    private func save(_ selected: Set<String>) {
        var preferences = ReleaseCalendarPreferences(data: preferenceData)
        var options = preferences.options(accountID: accountID)
        options.libraryIDs = selected
        preferences.save(options, accountID: accountID)
        preferenceData = preferences.data
    }
}

struct ReleaseCalendarSourceSettings: View {
    let accountID: String
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var preferenceData = Data()
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()

    private var options: ReleaseCalendarPreferences.Options {
        ReleaseCalendarPreferences(data: preferenceData).options(accountID: accountID)
    }

    var body: some View {
        Toggle("Episodes", isOn: source(\.showsEpisodes))
            .accessibilityIdentifier("calendar.preferences.episodes")
        Toggle("Movies", isOn: source(\.showsMovies))
        if options.showsMovies {
            ForEach([ReleaseCalendarEntry.Release.cinema, .digital, .physical]) { type in
                Toggle(type.title, isOn: movieFormat(type))
                    .accessibilityIdentifier("calendar.preferences.release.\(type.rawValue)")
            }
        }
    }

    private func source(_ keyPath: WritableKeyPath<ReleaseCalendarPreferences.Options, Bool>) -> Binding<Bool> {
        Binding(get: { options[keyPath: keyPath] }, set: { enabled in
            var preferences = ReleaseCalendarPreferences(data: preferenceData)
            var options = preferences.options(accountID: accountID)
            options[keyPath: keyPath] = enabled
            preferences.save(options, accountID: accountID)
            preferenceData = preferences.data
        })
    }

    private func movieFormat(_ type: ReleaseCalendarEntry.Release) -> Binding<Bool> {
        Binding(get: { HomeLayout(data: layoutData).releaseCalendar(accountID: accountID).releases.contains(type) },
                set: { enabled in
                    var layout = HomeLayout(data: layoutData)
                    var preferences = layout.releaseCalendar(accountID: accountID)
                    if enabled { preferences.releases.insert(type) } else { preferences.releases.remove(type) }
                    layout.setReleaseCalendar(preferences, accountID: accountID)
                    layoutData = layout.data
                })
    }
}


#if os(iOS)
private extension ReleaseCalendarSettingsView {
    struct CalendarSyncOwner: Equatable {
        let session: ServerSession
        let revision: UUID
    }

    struct CalendarPublishReview: Identifiable {
        let id = UUID()
        let owner: CalendarSyncOwner
        let review: MoonbaseCalendarFilterSync.Review
    }

    struct CalendarSyncWork: Equatable {
        enum Action: Equatable {
            case read(MoonbaseCalendarFilters.Group), review(MoonbaseCalendarFilters.Group)
            case publish(MoonbaseCalendarFilterSync.Review), verify(MoonbaseCalendarFilters.Group)

            var group: MoonbaseCalendarFilters.Group {
                switch self {
                case .read(let group), .review(let group), .verify(let group): group
                case .publish(let review): review.patch.group
                }
            }

            var requiresMergeEligibility: Bool {
                if case .verify = self { return false }
                return group == .merge
            }
        }

        let owner: CalendarSyncOwner
        let action: Action
    }

    enum CalendarSyncOutcome {
        case imported, absent, importRejected, upToDate, published, publishRejected, needsVerification, reviewAgain

        func title(for group: MoonbaseCalendarFilters.Group) -> LocalizedStringKey {
            if group == .homeRows {
                return switch self {
                case .imported: "Upcoming Home Rows Imported"
                case .absent: "No Saved Upcoming Home Rows"
                case .importRejected: "Upcoming Home Rows Could Not Be Imported"
                case .upToDate: "Upcoming Home Rows Already Up to Date"
                case .published: "Upcoming Home Rows Published"
                case .publishRejected: "Upcoming Home Rows Could Not Be Published"
                case .needsVerification: "Calendar Publish Needs Verification"
                case .reviewAgain: "Saved Upcoming Home Rows Differ. Review Again."
                }
            }
            if group == .views {
                return switch self {
                case .imported: "Calendar View Settings Imported"
                case .absent: "No Saved Calendar View Settings"
                case .importRejected: "Calendar View Settings Could Not Be Imported"
                case .upToDate: "Calendar View Settings Already Up to Date"
                case .published: "Calendar View Settings Published"
                case .publishRejected: "Calendar View Settings Could Not Be Published"
                case .needsVerification: "Calendar Publish Needs Verification"
                case .reviewAgain: "Saved Calendar View Settings Differ. Review Again."
                }
            }
            if group == .merge {
                return switch self {
                case .imported: "Upcoming Releases Merge Imported"
                case .absent: "No Saved Upcoming Releases Merge Setting"
                case .importRejected: "Upcoming Releases Merge Could Not Be Imported"
                case .upToDate: "Upcoming Releases Merge Already Up to Date"
                case .published: "Upcoming Releases Merge Published"
                case .publishRejected: "Upcoming Releases Merge Could Not Be Published"
                case .needsVerification: "Calendar Publish Needs Verification"
                case .reviewAgain: "Saved Upcoming Releases Merge Differs. Review Again."
                }
            }
            if group == .upcoming {
                return switch self {
                case .imported: "Upcoming Releases Settings Imported"
                case .absent: "No Saved Upcoming Releases Settings"
                case .importRejected: "Upcoming Releases Settings Could Not Be Imported"
                case .upToDate: "Upcoming Releases Settings Already Up to Date"
                case .published: "Upcoming Releases Settings Published"
                case .publishRejected: "Upcoming Releases Settings Could Not Be Published"
                case .needsVerification: "Calendar Publish Needs Verification"
                case .reviewAgain: "Saved Upcoming Releases Settings Differ. Review Again."
                }
            }
            if group == .presentation {
                return switch self {
                case .imported: "Calendar Appearance and Actions Imported"
                case .absent: "No Saved Calendar Appearance or Actions"
                case .importRejected: "Calendar Appearance and Actions Could Not Be Imported"
                case .upToDate: "Calendar Appearance and Actions Already Up to Date"
                case .published: "Calendar Appearance and Actions Published"
                case .publishRejected: "Calendar Appearance and Actions Could Not Be Published"
                case .needsVerification: "Calendar Publish Needs Verification"
                case .reviewAgain: "Saved Calendar Appearance and Actions Differ. Review Again."
                }
            }
            return switch self {
            case .imported: "Calendar Filters Imported"
            case .absent: "No Saved Calendar Filters"
            case .importRejected: "Calendar Filters Could Not Be Imported"
            case .upToDate: "Calendar Filters Already Up to Date"
            case .published: "Calendar Filters Published"
            case .publishRejected: "Calendar Filters Could Not Be Published"
            case .needsVerification: "Calendar Publish Needs Verification"
            case .reviewAgain: "Saved Calendar Filters Differ. Review Again."
            }
        }
    }

    var calendarSyncOwner: CalendarSyncOwner? {
        guard let session = libraryScope, UIDevice.current.userInterfaceIdiom == .phone, session.kind == .jellyfin,
              !session.token.isEmpty, kidsModePolicy.allows(.calendar), let calendarAccounts,
              !calendarAccounts.kidsMode.isEnabled, calendarAccounts.active == session else { return nil }
        return CalendarSyncOwner(session: session, revision: calendarAccounts.activeProfileRevision)
    }

    var previousCalendarViews: ReleaseCalendarViewPreferences? {
        guard let identifier = Bundle.main.bundleIdentifier,
              let stored = UserDefaults.standard.persistentDomain(forName: identifier) else { return nil }
        return ReleaseCalendarViewPreferences.legacyValues(stored)
    }

    var storedCalendarReceipts: [String: MoonbaseCalendarFilterSync.Pending]? {
        if calendarPendingData.isEmpty { return [:] }
        return try? JSONDecoder().decode([String: MoonbaseCalendarFilterSync.Pending].self, from: calendarPendingData)
    }

    var pendingCalendarPublish: MoonbaseCalendarFilterSync.Pending? { storedCalendarReceipts?[accountID] }

    func saveCalendarReceipt(_ pending: MoonbaseCalendarFilterSync.Pending?) throws {
        guard var receipts = storedCalendarReceipts else { throw MediaServerError.invalidResponse }
        receipts[accountID] = pending
        calendarPendingData = try JSONEncoder().encode(receipts)
    }

    @ViewBuilder var calendarSyncControls: some View {
        if let owner = calendarSyncOwner, calendarSyncCapability == owner {
            Button("Import Calendar Filters from Moonbase", systemImage: "arrow.down.circle") {
                beginCalendarSync(.read(.filters), owner: owner)
            }
            .disabled(calendarSyncWork != nil)
            .accessibilityIdentifier("calendar.preferences.import-filters")
            Button("Import Calendar Appearance and Actions from Moonbase", systemImage: "arrow.down.circle") {
                beginCalendarSync(.read(.presentation), owner: owner)
            }
            .disabled(calendarSyncWork != nil)
            .accessibilityIdentifier("calendar.preferences.import-presentation")
            if let pendingCalendarPublish {
                Button("Verify Calendar Publish", systemImage: "checkmark.circle") {
                    beginCalendarSync(.verify(pendingCalendarPublish.patch.group), owner: owner)
                }
                .disabled(calendarSyncWork != nil)
                .accessibilityIdentifier("calendar.preferences.verify-publish")
            } else {
                Button("Review and Publish Calendar Filters", systemImage: "arrow.up.circle") {
                    beginCalendarSync(.review(.filters), owner: owner)
                }
                .disabled(calendarSyncWork != nil || storedCalendarReceipts == nil)
                .accessibilityIdentifier("calendar.preferences.publish-filters")
                Button("Review and Publish Calendar Appearance and Actions", systemImage: "arrow.up.circle") {
                    beginCalendarSync(.review(.presentation), owner: owner)
                }
                .disabled(calendarSyncWork != nil || storedCalendarReceipts == nil)
                .accessibilityIdentifier("calendar.preferences.publish-presentation")
            }
            Menu("Upcoming Releases Sync", systemImage: "calendar.badge.clock") {
                Button("Import Upcoming Releases Settings from Moonbase", systemImage: "arrow.down.circle") {
                    beginCalendarSync(.read(.upcoming), owner: owner)
                }
                .accessibilityIdentifier("calendar.preferences.import-upcoming")
                if pendingCalendarPublish == nil {
                    Button("Review and Publish Upcoming Releases Settings", systemImage: "arrow.up.circle") {
                        beginCalendarSync(.review(.upcoming), owner: owner)
                    }
                    .disabled(storedCalendarReceipts == nil)
                    .accessibilityIdentifier("calendar.preferences.publish-upcoming")
                }
            }
            .disabled(calendarSyncWork != nil)
            .accessibilityIdentifier("calendar.preferences.upcoming-sync")
            Menu("Upcoming Home Rows Sync", systemImage: "rectangle.grid.1x2") {
                Button("Import Upcoming Home Rows from Moonbase", systemImage: "arrow.down.circle") {
                    beginCalendarSync(.read(.homeRows), owner: owner)
                }
                .accessibilityIdentifier("calendar.preferences.import-home-rows")
                if pendingCalendarPublish == nil {
                    Button("Review and Publish Upcoming Home Rows", systemImage: "arrow.up.circle") {
                        beginCalendarSync(.review(.homeRows), owner: owner)
                    }
                    .disabled(storedCalendarReceipts == nil)
                    .accessibilityIdentifier("calendar.preferences.publish-home-rows")
                }
            }
            .disabled(calendarSyncWork != nil)
            .accessibilityIdentifier("calendar.preferences.upcoming-home-rows-sync")
            Menu("Calendar Views Sync", systemImage: "calendar") {
                Button("Import Calendar View Settings from Moonbase", systemImage: "arrow.down.circle") {
                    beginCalendarSync(.read(.views), owner: owner)
                }
                .accessibilityIdentifier("calendar.preferences.import-views")
                if pendingCalendarPublish == nil {
                    Button("Review and Publish Calendar View Settings", systemImage: "arrow.up.circle") {
                        beginCalendarSync(.review(.views), owner: owner)
                    }
                    .disabled(storedCalendarReceipts == nil)
                    .accessibilityIdentifier("calendar.preferences.publish-views")
                }
            }
            .disabled(calendarSyncWork != nil)
            .accessibilityIdentifier("calendar.preferences.calendar-views-sync")
            if let calendarSyncOutcome {
                Text(calendarSyncOutcome.title(for: calendarSyncGroup))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("calendar.preferences.import-status")
            }
        }
    }

    var canMergeUpcoming: Bool {
        HomeLayout(data: homeLayoutData).canMergeUpcomingReleases(accountID: accountID)
    }

    func saveUpcomingMerge(_ enabled: Bool) {
        var layout = HomeLayout(data: homeLayoutData)
        var options = layout.releaseCalendar(accountID: accountID)
        guard options.merge != enabled else { return }
        options.merge = enabled
        layout.setReleaseCalendar(options, accountID: accountID)
        homeLayoutData = layout.data
    }

    @ViewBuilder var upcomingMergeSettings: some View {
        if let owner = calendarSyncOwner {
            Button {
                guard calendarSyncOwner == owner else { return }
                if !showsUpcomingMerge, !canMergeUpcoming { saveUpcomingMerge(false) }
                showsUpcomingMerge.toggle()
            } label: {
                HStack {
                    Text("Upcoming Releases Merge")
                    Spacer()
                    Image(systemName: showsUpcomingMerge ? "chevron.down" : "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .accessibilityValue(showsUpcomingMerge ? Text("Expanded") : Text("Collapsed"))
            .accessibilityIdentifier("calendar.preferences.upcoming-merge")
            if showsUpcomingMerge {
                Toggle("Merge Movie and TV Releases", isOn: Binding(
                    get: { canMergeUpcoming && HomeLayout(data: homeLayoutData).releaseCalendar(accountID: accountID).merge },
                    set: { enabled in
                        guard calendarSyncOwner == owner, canMergeUpcoming else { return }
                        saveUpcomingMerge(enabled)
                    }
                ))
                .disabled(!canMergeUpcoming)
                .accessibilityIdentifier("calendar.preferences.release-merge")

                if calendarSyncCapability == owner {
                    Button("Import Upcoming Releases Merge from Moonbase", systemImage: "arrow.down.circle") {
                        beginCalendarSync(.read(.merge), owner: owner)
                    }
                    .disabled(!canMergeUpcoming || calendarSyncWork != nil)
                    .accessibilityIdentifier("calendar.preferences.import-merge")
                    if pendingCalendarPublish == nil {
                        Button("Review and Publish Upcoming Releases Merge", systemImage: "arrow.up.circle") {
                            beginCalendarSync(.review(.merge), owner: owner)
                        }
                        .disabled(!canMergeUpcoming || calendarSyncWork != nil || storedCalendarReceipts == nil)
                        .accessibilityIdentifier("calendar.preferences.publish-merge")
                    }
                }
            }
        }
    }

    func calendarPublishSheet(_ presentation: CalendarPublishReview) -> some View {
        let patch = presentation.review.patch
        let title: LocalizedStringKey = switch patch.group {
        case .filters: "Publish Calendar Filters"
        case .presentation: "Publish Calendar Appearance and Actions"
        case .upcoming: "Publish Upcoming Releases Settings"
        case .merge: "Publish Upcoming Releases Merge"
        case .views: "Publish Calendar View Settings"
        case .homeRows: "Publish Upcoming Home Rows"
        }
        return NavigationStack {
            Form {
                if let rows = patch.upcomingHomeRows {
                    if let movies = rows.movies {
                        LabeledContent("Upcoming Movies") { Text(movies ? "On" : "Off") }
                            .accessibilityIdentifier("calendar.publish.review.home-rows.movies")
                    }
                    if let shows = rows.shows {
                        LabeledContent("Upcoming TV Shows") { Text(shows ? "On" : "Off") }
                            .accessibilityIdentifier("calendar.publish.review.home-rows.shows")
                    }
                }
                if let views = patch.calendarViews {
                    if let display = views.display {
                        LabeledContent("Calendar Layout") { Text(display.title) }
                            .accessibilityIdentifier("calendar.publish.review.views.style")
                    }
                    if let scope = views.scope {
                        LabeledContent("Calendar Scope") { Text(scope.title) }
                            .accessibilityIdentifier("calendar.publish.review.views.scope")
                    }
                    if let spoilerSafe = views.spoilerSafe {
                        LabeledContent("Spoiler Safe") { Text(spoilerSafe ? "On" : "Off") }
                            .accessibilityIdentifier("calendar.publish.review.views.spoilers")
                    }
                    if let unmonitored = views.includeUnmonitored {
                        LabeledContent("Include Unmonitored") { Text(unmonitored ? "On" : "Off") }
                            .accessibilityIdentifier("calendar.publish.review.views.unmonitored")
                    }
                }
                if let merge = patch.upcomingMerge?.enabled {
                    LabeledContent("Merge Movie and TV Releases") { Text(merge ? "On" : "Off") }
                        .accessibilityIdentifier("calendar.publish.review.merge")
                }
                if let upcomingReleases = patch.upcomingReleases {
                    ForEach(MoonbaseUpcomingReleases.Field.allCases) { field in
                        if let value = upcomingReleases[field] {
                            LabeledContent(LocalizedStringKey(field.title)) { Text(value ? "On" : "Off") }
                                .accessibilityIdentifier("calendar.publish.review.upcoming.\(field.rawValue)")
                        }
                    }
                }
                if let appearance = patch.presentation {
                    calendarPresentationReview(appearance)
                }
                if let episodes = patch.showsEpisodes {
                    LabeledContent("Episodes") { Text(episodes ? "On" : "Off") }
                        .accessibilityIdentifier("calendar.publish.review.episodes")
                }
                if let movies = patch.showsMovies {
                    LabeledContent("Movies") { Text(movies ? "On" : "Off") }
                        .accessibilityIdentifier("calendar.publish.review.movies")
                }
                if let specials = patch.showsSpecials {
                    LabeledContent("Include Specials") { Text(specials ? "On" : "Off") }
                        .accessibilityIdentifier("calendar.publish.review.specials")
                }
                if let libraries = patch.libraryIDs {
                    LabeledContent("Libraries") {
                        if libraries.isEmpty { Text("All Libraries") }
                        else { Text(presentation.review.libraryNames.formatted()) }
                    }
                    .accessibilityIdentifier("calendar.publish.review.libraries")
                }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { calendarPublishReview = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Publish") {
                        calendarPublishReview = nil
                        beginCalendarSync(.publish(presentation.review), owner: presentation.owner)
                    }
                }
            }
        }
    }

    @ViewBuilder
    func calendarPresentationReview(_ appearance: MoonbaseCalendarPresentation) -> some View {
        if let weekStart = appearance.weekStart {
            LabeledContent("Week Starts On") { Text(weekStart.title) }
                .accessibilityIdentifier("calendar.publish.review.week")
        }
        if let colorMode = appearance.colorMode {
            LabeledContent("Color By") { Text(colorMode == .type ? "Release Type" : "Status") }
                .accessibilityIdentifier("calendar.publish.review.color")
        }
        if let artwork = appearance.artwork {
            LabeledContent("Countdown Artwork") { Text(artwork == .poster ? "Poster" : "Thumbnail") }
                .accessibilityIdentifier("calendar.publish.review.artwork")
        }
        if let selection = appearance.selection {
            LabeledContent("Selecting a Release") { Text(selection == .details ? "Open Details" : "Play") }
                .accessibilityIdentifier("calendar.publish.review.selection")
        }
        calendarPresentationToggle("Show Calendar in Navigation", value: appearance.showsNavigation, id: "navigation")
        calendarPresentationToggle("Show Episode Badges", value: appearance.showsBadges, id: "badges")
        calendarPresentationToggle("Show Seerr Request Button", value: appearance.offersRequests, id: "requests")
        calendarPresentationToggle("Reminders", value: appearance.offersReminders, id: "reminders")
    }

    @ViewBuilder
    func calendarPresentationToggle(_ title: LocalizedStringKey, value: Bool?, id: String) -> some View {
        if let value {
            LabeledContent(title) { Text(value ? "On" : "Off") }
                .accessibilityIdentifier("calendar.publish.review.\(id)")
        }
    }

    func beginCalendarSync(_ action: CalendarSyncWork.Action, owner: CalendarSyncOwner) {
        guard calendarSyncWork == nil, calendarSyncOwner == owner,
              !action.requiresMergeEligibility || canMergeUpcoming else { return }
        calendarSyncOutcome = nil
        calendarSyncGroup = action.group
        calendarSyncWork = CalendarSyncWork(owner: owner, action: action)
    }

    func runCalendarSync(_ work: CalendarSyncWork) async {
        func isCurrent() -> Bool {
            calendarSyncOwner == work.owner && calendarSyncWork == work
                && (!work.action.requiresMergeEligibility || canMergeUpcoming)
        }
        defer { if calendarSyncWork == work { calendarSyncWork = nil } }
        guard isCurrent(), calendarSyncCapability == work.owner, !Task.isCancelled else { return }
        func localOptions() -> ReleaseCalendarPreferences.Options {
            ReleaseCalendarPreferences(data: preferenceData).options(accountID: accountID)
        }
        let group = work.action.group
        func localFields() -> MoonbaseCalendarFilters {
            if group == .homeRows {
                let layout = HomeLayout(data: homeLayoutData)
                return .init(upcomingHomeRows: .init(
                    movies: layout.isEnabled(row: HomeReleaseSection.movies.id, accountID: accountID),
                    shows: layout.isEnabled(row: HomeReleaseSection.shows.id, accountID: accountID)
                ))
            }
            if group == .views {
                return MoonbaseCalendarFilters(calendarViews: localOptions().viewPreferences ?? .init())
            }
            if group == .merge {
                return MoonbaseCalendarFilters(upcomingMergeEnabled: HomeLayout(data: homeLayoutData).releaseCalendar(accountID: accountID).merge)
            }
            if group == .upcoming {
                return MoonbaseCalendarFilters(upcomingReleases: HomeLayout(data: homeLayoutData).releaseCalendar(accountID: accountID))
            }
            return MoonbaseCalendarFilters(localOptions(), group: group)
        }
        let original = localFields()
        func isUnedited() -> Bool { isCurrent() && localFields() == original }
        let client = MoonbaseCalendarFilterSync(server: MediaServer(session: work.owner.session))
        do {
            guard try await client.supportsSync(whileCurrent: isCurrent) else { throw MediaServerError.invalidResponse }
            switch work.action {
            case .read:
                let selection = try await client.selection(group: group, whileCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                guard isUnedited() else { throw MediaServerError.invalidResponse }
                guard let selection else {
                    calendarSyncOutcome = .absent
                    return
                }
                if let rows = selection.filters.upcomingHomeRows {
                    var layout = HomeLayout(data: homeLayoutData)
                    if rows.apply(to: &layout, accountID: accountID) { homeLayoutData = layout.data }
                    calendarSyncOutcome = .imported
                    return
                }
                if let merge = selection.filters.upcomingMerge?.enabled {
                    saveUpcomingMerge(merge)
                    calendarSyncOutcome = .imported
                    return
                }
                if let upcomingReleases = selection.filters.upcomingReleases {
                    var layout = HomeLayout(data: homeLayoutData)
                    let current = layout.releaseCalendar(accountID: accountID)
                    let applied = upcomingReleases.applying(to: current)
                    if applied != current {
                        layout.setReleaseCalendar(applied, accountID: accountID)
                        homeLayoutData = layout.data
                    }
                    calendarSyncOutcome = .imported
                    return
                }
                var saved = ReleaseCalendarPreferences(data: preferenceData)
                let current = saved.options(accountID: accountID)
                let applied: ReleaseCalendarPreferences.Options
                if let views = selection.filters.calendarViews {
                    var updated = current
                    updated.viewPreferences = views.applying(to: current.viewPreferences ?? .init())
                    applied = updated
                } else {
                    applied = try selection.filters.applying(to: current, authorizedLibraries: selection.authorizedLibraries)
                }
                if applied != current {
                    saved.save(applied, accountID: accountID)
                    preferenceData = saved.data
                }
                calendarSyncOutcome = .imported
            case .review:
                guard pendingCalendarPublish == nil, storedCalendarReceipts != nil else { return }
                let review = try await client.review(local: original, whileCurrent: isUnedited)
                guard isUnedited(), !Task.isCancelled else { return }
                if let review { calendarPublishReview = .init(owner: work.owner, review: review) }
                else { calendarSyncOutcome = .upToDate }
            case .publish(let review):
                guard review.local == original, pendingCalendarPublish == nil else { throw MediaServerError.invalidResponse }
                do {
                    try await client.publish(review, whileCurrent: isUnedited) { pending in
                        guard pendingCalendarPublish == nil else { throw MediaServerError.invalidResponse }
                        try saveCalendarReceipt(pending)
                    }
                } catch MoonbaseCalendarFilterSync.PublishError.refused {
                    guard isCurrent(), var pending = pendingCalendarPublish else { return }
                    pending.explicitlyRefused = true
                    try saveCalendarReceipt(pending)
                    calendarSyncOutcome = .needsVerification
                    return
                }
                try await verifyCalendarPublish(client, whileCurrent: isCurrent)
            case .verify:
                try await verifyCalendarPublish(client, whileCurrent: isCurrent)
            }
        } catch where !Task.isCancelled && isCurrent() {
            switch work.action {
            case .read: calendarSyncOutcome = .importRejected
            case .review: calendarSyncOutcome = .publishRejected
            case .publish, .verify:
                calendarSyncOutcome = pendingCalendarPublish == nil ? .publishRejected : .needsVerification
            }
        } catch {}
    }

    func verifyCalendarPublish(_ client: MoonbaseCalendarFilterSync, whileCurrent: () -> Bool) async throws {
        guard let pending = pendingCalendarPublish else { return }
        let result = try await client.verify(pending, whileCurrent: whileCurrent)
        guard whileCurrent(), !Task.isCancelled, pendingCalendarPublish == pending else { return }
        switch result {
        case .confirmed:
            try saveCalendarReceipt(nil)
            calendarSyncOutcome = .published
        case .reviewAgain:
            try saveCalendarReceipt(nil)
            calendarSyncOutcome = .reviewAgain
        case .uncertain:
            calendarSyncOutcome = .needsVerification
        }
    }
}
#endif
