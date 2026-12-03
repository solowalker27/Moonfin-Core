import SwiftUI

struct ReleaseCalendarView: View {
    let client: ReleaseCalendarClient
    let libraries: [MediaItem]
    @Environment(\.calendar) private var userCalendar
    @State private var month = Date.now
    @State private var entries: [ReleaseCalendarEntry] = []
    @State private var filter = ReleaseCalendarFilter()
    @State private var selectedDay: Date?
    @State private var showingMonth = false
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

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = userCalendar.timeZone
        calendar.firstWeekday = userCalendar.firstWeekday
        return calendar
    }

    private var window: ReleaseCalendarWindow { ReleaseCalendarWindow(monthContaining: month, calendar: calendar) }
    private var effectiveFilter: ReleaseCalendarFilter {
        var current = filter
        current.scope = scope
        current.spoilerSafe = spoilerSafe
        return current
    }

    private var byDay: [Date: [ReleaseCalendarEntry]] {
        let current = effectiveFilter
        return Dictionary(grouping: entries.filter { current.allows($0, progress: progress) }) {
            calendar.startOfDay(for: $0.date)
        }
    }

    private var query: Query { Query(window: window, unmonitored: includeUnmonitored, retry: retry) }
    private var progressQuery: ProgressQuery { ProgressQuery(enabled: effectiveFilter.requiresProgress, revision: entriesRevision) }

    private var waitingForProgress: Bool {
        progressQuery.enabled && !entries.isEmpty && completedProgressRevision != entriesRevision
    }

    var body: some View {
        let byDay = byDay
        List {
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

                if showingMonth {
                    monthGrid(byDay: byDay)
                }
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
            } else {
                let days = showingMonth ? selectedDay.map { [$0] } ?? [] : byDay.keys.sorted()
                if days.isEmpty || days.allSatisfy({ byDay[$0]?.isEmpty ?? true }) {
                    ContentUnavailableView("No Releases", systemImage: "calendar",
                                           description: Text("Choose another day or adjust the filters."))
                } else {
                    ForEach(days, id: \.self) { day in
                        Section(day.formatted(.dateTime.weekday(.wide).month().day())) {
                            ForEach(byDay[day] ?? []) { entry in
                                let presentation = entry.presentation(hidingSpoilers: effectiveFilter.hidesSpoilers(entry, progress: progress))
                                NavigationLink {
                                    ReleaseEntryView(client: client, entry: entry, presentation: presentation)
                                } label: {
                                    releaseRow(entry, presentation: presentation)
                                }
                                .accessibilityIdentifier("calendar.release.\(entry.id)")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Release Calendar")
        .toolbar {
            Menu("Calendar Options", systemImage: "ellipsis.circle") {
                Button("Today", systemImage: "calendar") {
                    month = .now
                    selectedDay = calendar.startOfDay(for: .now)
                }
                Toggle("Month Grid", isOn: $showingMonth)
                Toggle("My Shows Only", isOn: Binding(
                    get: { scope == .myShows },
                    set: { scope = $0 ? .myShows : .everything }
                ))
                Toggle("Spoiler Safe", isOn: $spoilerSafe)
                Toggle("Include Specials", isOn: $filter.showSpecials)
                Toggle("Include Unmonitored", isOn: $includeUnmonitored)
                Menu("Release Types") {
                    ForEach(ReleaseCalendarEntry.Release.allCases) { release in
                        Toggle(release.title, isOn: binding(release, through: $filter.releases))
                    }
                }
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
        .task(id: query) { await load() }
        .task(id: progressQuery) { await loadProgress() }
        #if os(iOS)
        .refreshable { await load() }
        #endif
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
        let start = window.interval.start
        let weekday = calendar.component(.weekday, from: start)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        let days = calendar.range(of: .day, in: .month, for: start) ?? 1..<1
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: 7)
        return LazyVGrid(columns: columns, spacing: 7) {
            ForEach(0..<7, id: \.self) { index in
                let symbol = calendar.veryShortStandaloneWeekdaySymbols[(index + calendar.firstWeekday - 1) % 7]
                Text(symbol).font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            ForEach(0..<leading, id: \.self) { _ in Color.clear.frame(height: 1) }
            ForEach(days, id: \.self) { day in
                let date = window.addingDays(day - 1, to: start)
                let count = byDay[date]?.count ?? 0
                Button {
                    selectedDay = date
                } label: {
                    Text(day.formatted())
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .tint(date == selectedDay ? .accentColor : count > 0 ? .secondary : nil)
                .accessibilityLabel(Text(date, format: .dateTime.weekday().month().day()))
                .accessibilityValue(Text("\(count) releases"))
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
                    if let badge = entry.badge { Text(badge) }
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
        let query = self.query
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

private struct ReleaseEntryView: View {
    let client: ReleaseCalendarClient
    let entry: ReleaseCalendarEntry
    let presentation: ReleaseCalendarPresentation

    @Environment(\.calendar) private var calendar
    @State private var media: MediaItem?
    @State private var reminder: Bool?
    @State private var saving = false
    @State private var message: String?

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
                if let badge = entry.badge { Text(badge) }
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
            if let key = entry.reminderKey, let reminders = try? await client.reminderKeys() {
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

private struct ReleaseCalendarArtworkView: View {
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
