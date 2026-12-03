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
    @AppStorage("calendarIncludeUnmonitored") private var includeUnmonitored = false

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = userCalendar.timeZone
        calendar.firstWeekday = userCalendar.firstWeekday
        return calendar
    }

    private var window: ReleaseCalendarWindow { ReleaseCalendarWindow(monthContaining: month, calendar: calendar) }
    private var byDay: [Date: [ReleaseCalendarEntry]] {
        Dictionary(grouping: entries.filter(filter.allows)) { calendar.startOfDay(for: $0.date) }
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
            } else {
                let days = showingMonth ? selectedDay.map { [$0] } ?? [] : byDay.keys.sorted()
                if days.isEmpty || days.allSatisfy({ byDay[$0]?.isEmpty ?? true }) {
                    ContentUnavailableView("No Releases", systemImage: "calendar",
                                           description: Text("Choose another day or adjust the filters."))
                } else {
                    ForEach(days, id: \.self) { day in
                        Section(day.formatted(.dateTime.weekday(.wide).month().day())) {
                            ForEach(byDay[day] ?? []) { entry in
                                NavigationLink {
                                    ReleaseEntryView(client: client, entry: entry)
                                } label: {
                                    releaseRow(entry)
                                }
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
        }
        .task(id: Query(window: window, unmonitored: includeUnmonitored, retry: retry)) {
            await load()
        }
        #if os(iOS)
        .refreshable { await load() }
        #endif
    }

    private struct Query: Equatable { let window: ReleaseCalendarWindow; let unmonitored: Bool; let retry: Int }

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

    private func releaseRow(_ entry: ReleaseCalendarEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(entry.title).font(.headline)
            if let subtitle = entry.subtitle { Text(subtitle) }
            HStack {
                Text(entry.release.title)
                if entry.hasTime { Text(entry.date, format: .dateTime.hour().minute()) }
                if let badge = entry.badge { Text(badge) }
                if entry.playableID != nil { Text("Available") }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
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
        loading = true
        error = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            let result = try await client.load(window: window, includeUnmonitored: includeUnmonitored)
            try Task.checkCancellation()
            entries = result
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
    }
}

private struct ReleaseEntryView: View {
    let client: ReleaseCalendarClient
    let entry: ReleaseCalendarEntry

    @State private var media: MediaItem?
    @State private var reminder: Bool?
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                if let subtitle = entry.subtitle { Text(subtitle).font(.headline) }
                if let season = entry.season, let episode = entry.episode {
                    LabeledContent("Episode", value: "S\(season) E\(episode)")
                }
                LabeledContent(entry.release.title) {
                    Text(entry.date, format: entry.hasTime ? .dateTime.month().day().hour().minute() : .dateTime.month().day())
                }
                if let badge = entry.badge { Text(badge) }
                if let overview = entry.overview { Text(overview) }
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
