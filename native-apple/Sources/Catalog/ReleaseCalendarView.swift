import SwiftUI

struct ReleaseCalendarView: View {
    let client: ReleaseCalendarClient
    let libraries: [MediaItem]
    let availability: ReleaseCalendarAvailability
    @Environment(\.calendar) private var userCalendar
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var preferenceData = Data()
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @State private var showsSettings = false
    @State private var month = Date.now
    @State private var entries: [ReleaseCalendarEntry] = []
    @State private var filter = ReleaseCalendarFilter()
    @State private var selectedDay: Date?
    @AppStorage("calendarDisplay") private var display = ReleaseCalendarDisplay.agenda
    @State private var loading = false
    @State private var error: String?
    @State private var retry = 0
    @State private var loadRequest: UUID?
    @State private var entriesRevision = 0
    @State private var completedProgressRevision: Int?
    @State private var progress: [String: ReleaseCalendarSeriesProgress] = [:]
    @AppStorage("calendarScope") private var scope = ReleaseCalendarScope.everything
    @AppStorage("calendarSpoilerSafe") private var spoilerSafe = false
    @AppStorage("calendarIncludeUnmonitored") private var includeUnmonitored = false

    private var accountID: String { client.server.session.accountID }
    private var preferences: ReleaseCalendarPreferences.Options {
        ReleaseCalendarPreferences(data: preferenceData).options(accountID: accountID)
    }
    private var calendar: Calendar { preferences.weekStart.calendar(basedOn: userCalendar) }

    private var window: ReleaseCalendarWindow { ReleaseCalendarWindow(monthContaining: month, calendar: calendar) }
    private var showingMonth: Bool { display == .month }
    private var effectiveFilter: ReleaseCalendarFilter {
        var current = filter
        current.scope = scope
        current.spoilerSafe = spoilerSafe
        current.showSpecials = preferences.showsSpecials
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
        guard display == .countdown else { return Query(window: window, unmonitored: includeUnmonitored, retry: retry) }
        return Query(window: .countdown(containing: .now, calendar: calendar, configuration: availability.countdown),
                     unmonitored: includeUnmonitored, retry: retry)
    }
    private var progressQuery: ProgressQuery { ProgressQuery(enabled: effectiveFilter.requiresProgress, revision: entriesRevision) }

    private var waitingForProgress: Bool {
        progressQuery.enabled && !entries.isEmpty && completedProgressRevision != entriesRevision
    }

    var body: some View {
        Group {
            if display == .countdown {
                TimelineView(.periodic(from: .now, by: 20)) { context in
                    releaseList(now: context.date)
                }
            } else {
                releaseList(now: .now)
            }
        }
        .navigationTitle("Release Calendar")
        .toolbar {
            Menu("Calendar Options", systemImage: "ellipsis.circle") {
                Button("Today", systemImage: "calendar") {
                    month = .now
                    selectedDay = calendar.startOfDay(for: .now)
                }
                Menu("Calendar Layout") {
                    ForEach(ReleaseCalendarDisplay.allCases) { choice in
                        Button {
                            display = choice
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
                Toggle("My Shows Only", isOn: Binding(
                    get: { scope == .myShows },
                    set: { scope = $0 ? .myShows : .everything }
                ))
                Toggle("Spoiler Safe", isOn: $spoilerSafe)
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
                Toggle("Include Unmonitored", isOn: $includeUnmonitored)
                Menu("Release Types") { ReleaseCalendarSourceSettings(accountID: accountID) }
                Button("Calendar Settings", systemImage: "gearshape") { showsSettings = true }
                if !libraries.isEmpty {
                    Menu("Libraries") {
                        ForEach(libraries) { library in
                            Toggle(library.name, isOn: binding(library.id, through: $filter.libraryIDs))
                        }
                    }
                }
            }
            .accessibilityIdentifier("calendar.options")
        }
        .sheet(isPresented: $showsSettings) {
            NavigationStack {
                ReleaseCalendarSettingsView(accountID: accountID)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showsSettings = false }
                        }
                    }
            }
        }
        .task(id: query) { await load() }
        .task(id: progressQuery) { await loadProgress() }
        #if os(iOS)
        .refreshable { await load() }
        #endif
    }

    private func releaseList(now: Date) -> some View {
        let byDay = byDay
        return List {
            if display != .countdown {
                monthNavigation(byDay: byDay)
            }
            if loading {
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
                agendaSections(byDay: byDay)
            }
        }
    }

    private func monthNavigation(byDay: [Date: [ReleaseCalendarEntry]]) -> some View {
        Section {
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

            if showingMonth { monthGrid(byDay: byDay) }
        }
    }

    @ViewBuilder
    private func agendaSections(byDay: [Date: [ReleaseCalendarEntry]]) -> some View {
        let days = showingMonth ? selectedDay.map { [$0] } ?? [] : byDay.keys.sorted()
        if days.isEmpty || days.allSatisfy({ byDay[$0]?.isEmpty ?? true }) {
            ContentUnavailableView("No Releases", systemImage: "calendar",
                                   description: Text("Choose another day or adjust the filters."))
        } else {
            ForEach(days, id: \.self) { day in
                Section(day.formatted(.dateTime.weekday(.wide).month().day())) {
                    ForEach(byDay[day] ?? []) { releaseLink($0) }
                }
            }
        }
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
                releaseLink(featured)
            }
            if !countdown.thisWeek.isEmpty {
                Section("Coming Up This Week") {
                    ForEach(countdown.thisWeek) { releaseLink($0) }
                }
            }
            if !countdown.readyToWatch.isEmpty {
                Section("Ready to Watch") {
                    ForEach(countdown.readyToWatch) { releaseLink($0) }
                }
            }
        } else {
            ContentUnavailableView("Nothing Upcoming", systemImage: "calendar")
        }
    }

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

    private func releaseLink(_ entry: ReleaseCalendarEntry) -> some View {
        let hidesSpoilers = ReleaseCalendarFilter(spoilerSafe: spoilerSafe).hidesSpoilers(entry, progress: progress)
        let presentation = entry.presentation(hidingSpoilers: hidesSpoilers)
        return NavigationLink {
            ReleaseEntryView(client: client, entry: entry, presentation: presentation,
                             supportsReminders: availability.supportsReminders)
        } label: {
            releaseRow(entry, presentation: presentation)
        }
        .accessibilityIdentifier("calendar.release.\(entry.id)")
    }

    private struct Query: Equatable {
        let window: ReleaseCalendarWindow
        let unmonitored: Bool
        let retry: Int
    }

    private struct ProgressQuery: Equatable {
        let enabled: Bool
        let revision: Int
    }

    private func monthGrid(byDay: [Date: [ReleaseCalendarEntry]]) -> some View {
        let calendar = calendar
        let window = window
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
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .tint(date == selectedDay ? .accentColor : count > 0 ? .secondary : nil)
                .accessibilityLabel(Text(date, format: .dateTime.weekday().month().day()))
                .accessibilityValue(hasPremiere ? Text("\(count) releases, new premiere") : Text("\(count) releases"))
                .accessibilityAddTraits(date == selectedDay ? .isSelected : [])
            }
        }
    }

    private func releaseRow(_ entry: ReleaseCalendarEntry, presentation: ReleaseCalendarPresentation) -> some View {
        HStack(spacing: 12) {
            if let image = presentation.imageURL {
                ReleaseCalendarArtworkView(url: image, width: 42, height: 58)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.title).font(.headline)
                if let subtitle = presentation.subtitle { Text(subtitle) }
                HStack {
                    Text(entry.release.title)
                    if entry.hasTime { Text(entry.date, format: .dateTime.hour().minute()) }
                    if let badge = preferences.badge(for: entry) { Text(badge) }
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(entry.availability(at: context.date, calendar: calendar).title)
                    }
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

    private func load() async {
        let query = query
        let request = UUID()
        loadRequest = request
        loading = true
        error = nil
        defer { if loadRequest == request, !Task.isCancelled { loading = false } }
        do {
            let result = try await client.load(window: query.window, includeUnmonitored: query.unmonitored)
            try Task.checkCancellation()
            guard loadRequest == request else { return }
            entries = result
            entriesRevision += 1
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

    @Environment(\.calendar) private var calendar
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var preferenceData = Data()
    @State private var media: MediaItem?
    @State private var reminder: Bool?
    @State private var saving = false
    @State private var message: String?

    private var preferences: ReleaseCalendarPreferences.Options {
        ReleaseCalendarPreferences(data: preferenceData).options(accountID: client.server.session.accountID)
    }

    var body: some View {
        Form {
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
            if let media {
                NavigationLink(value: media) { Label("Open in Library", systemImage: "play.circle") }
            }
            if let reminder, entry.playableID == nil {
                Button(reminder ? "Remove Reminder" : "Remind Me", systemImage: reminder ? "bell.slash" : "bell") {
                    Task { await setReminder(!reminder) }
                }
                .disabled(saving)
            }
        }
        .navigationTitle(entry.title)
        .task {
            if supportsReminders, entry.playableID == nil, let key = entry.reminderKey,
               let reminders = try? await client.reminderKeys() {
                reminder = reminders.contains(key)
            }
        }
        .task {
            if let id = entry.playableID ?? entry.itemID { media = try? await client.server.item(id) }
        }
        .alert("Release Reminder", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func setReminder(_ enabled: Bool) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await client.setReminder(enabled, entry: entry)
            reminder = enabled
        } catch { message = error.localizedDescription }
    }
}

struct ReleaseCalendarArtworkView: View {
    let url: URL
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Image(systemName: "film")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: height)
        .background(.quaternary)
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}
