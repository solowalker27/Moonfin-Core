import SwiftUI

struct AdministrationActivityView: View {
    let client: ServerAdministrationClient
    let session: ServerSession
    @Environment(\.scenePhase) private var scenePhase

    @State private var filter = AdministrationActivityFilter()
    @State private var entries: [AdministrationActivityEntry] = []
    @State private var names: [String: String] = [:]
    @State private var lookedUpUsers: Set<String> = []
    @State private var nextIndex: Int?
    @State private var totalCount: Int?
    @State private var firstPageIDs: [String] = []
    @State private var isLoading = true
    @State private var loadID = UUID()
    @State private var failure: String?
    @State private var selectedEntry: AdministrationActivityEntry?
    #if os(iOS)
    @State private var showDates = false
    #endif

    var body: some View {
        List {
            Section("Filters") {
                Picker("Activity", selection: $filter.mode) {
                    ForEach(AdministrationActivityMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
                }
                if !client.isEmby {
                    Picker("Level", selection: $filter.severity) {
                        Text("All Levels").tag(Optional<AdministrationActivitySeverity>.none)
                        ForEach(AdministrationActivitySeverity.allCases) { level in
                            Text(level.rawValue).tag(Optional(level))
                        }
                    }
                    if filter.mode != .system {
                        Picker("User", selection: $filter.username) {
                            Text("All Users").tag(Optional<String>.none)
                            ForEach(usernames, id: \.self) { name in Text(name).tag(Optional(name)) }
                        }
                    }
                    #if os(iOS)
                    Button("Date Range", systemImage: "calendar") { showDates = true }
                    if let start = filter.minimumDate, let end = filter.maximumDate {
                        LabeledContent("Dates") {
                            Text("\(start, format: .dateTime.month().day().year()) – \(end, format: .dateTime.month().day().year())")
                        }
                        Button("Clear Dates") {
                            filter.minimumDate = nil
                            filter.maximumDate = nil
                        }
                    }
                    #endif
                }
            }
            Section {
                if entries.isEmpty && !isLoading && failure == nil {
                    Text("No activity entries.").foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    Button {
                        selectedEntry = entry
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(displayName(entry))
                            if let summary = entry.shortOverview, !summary.isEmpty, summary != entry.name {
                                Text(summary).lineLimit(2).foregroundStyle(.secondary)
                            }
                            HStack {
                                Label(entry.severity.rawValue, systemImage: icon(for: entry.severity))
                                if let name = name(for: entry.userID) { Text(name) }
                                if let date = entry.date { Text(date, format: .dateTime.month().day().hour().minute()) }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
                if isLoading {
                    ProgressView("Loading Activity")
                } else if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Retry") { Task { await load(startIndex: nextIndex ?? 0) } }
                } else if let nextIndex {
                    Button("Load More") { Task { await load(startIndex: nextIndex) } }
                        .onScrollVisibilityChange { visible in
                            if visible { Task { await load(startIndex: nextIndex) } }
                        }
                }
            } header: {
                Text("Entries")
            } footer: {
                if let totalCount, totalCount > 0 { Text("\(entries.count) of \(totalCount) entries") }
            }
        }
        .navigationTitle("Activity Log")
        .toolbar {
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await load(startIndex: 0) } }
            }
        }
        .task(id: filter) { await load(startIndex: 0) }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(15))
                    await updateIfActivityChanged()
                } catch {
                    return
                }
            }
        }
        .task {
            guard !client.isEmby, let users = try? await client.activityUsers() else { return }
            for user in users {
                names[user.id.lowercased()] = user.name
            }
        }
        #if os(iOS)
        .refreshable { await load(startIndex: 0) }
        .sheet(isPresented: $showDates) {
            AdministrationActivityDates(start: filter.minimumDate, end: filter.maximumDate) { start, end in
                filter.minimumDate = start
                filter.maximumDate = end
            }
        }
        #endif
        .sheet(item: $selectedEntry) { entry in
            AdministrationActivityDetail(entry: entry, name: name(for: entry.userID), session: session)
        }
    }

    private var usernames: [String] { Set(names.values).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    private func displayName(_ entry: AdministrationActivityEntry) -> String {
        entry.name.isEmpty ? entry.type ?? "Activity Entry" : entry.name
    }

    private func name(for id: String?) -> String? {
        guard let id else { return nil }
        return names[id.lowercased()]
    }

    private func icon(for severity: AdministrationActivitySeverity) -> String {
        switch severity {
        case .warning: "exclamationmark.triangle"
        case .error, .critical: "exclamationmark.octagon"
        case .debug, .trace: "ladybug"
        default: "info.circle"
        }
    }

    private func load(startIndex: Int) async {
        if startIndex > 0, isLoading || startIndex != nextIndex { return }
        let id = UUID()
        loadID = id
        isLoading = true
        failure = nil
        if startIndex == 0 { nextIndex = nil }
        let requestedFilter = filter
        do {
            let page = try await client.activity(filter: requestedFilter, startIndex: startIndex)
            guard loadID == id, requestedFilter == filter, !Task.isCancelled else { return }
            isLoading = false
            await show(page, replacing: startIndex == 0)
        } catch {
            guard loadID == id, requestedFilter == filter, !Task.isCancelled else { return }
            failure = error.localizedDescription
            isLoading = false
        }
    }

    private func updateIfActivityChanged() async {
        guard !isLoading, failure == nil, selectedEntry == nil else { return }
        let requestedFilter = filter
        let id = loadID
        guard let page = try? await client.activity(filter: requestedFilter, startIndex: 0),
              !Task.isCancelled, loadID == id, requestedFilter == filter,
              page.entries.map(\.id) != firstPageIDs else { return }
        await show(page, replacing: true)
    }

    private func show(_ page: AdministrationActivityPage, replacing: Bool) async {
        var knownIDs = Set(replacing ? [] : entries.map(\.id))
        let newEntries = page.entries.filter { knownIDs.insert($0.id).inserted }
        entries = replacing ? newEntries : entries + newEntries
        if replacing { firstPageIDs = page.entries.map(\.id) }
        nextIndex = page.nextIndex
        totalCount = page.totalCount
        if client.isEmby { await resolveNames(in: newEntries) }
    }

    private func resolveNames(in entries: [AdministrationActivityEntry]) async {
        for userID in Set(entries.compactMap(\.userID)) where userID != "0" && !userID.isEmpty {
            guard !Task.isCancelled else { return }
            guard lookedUpUsers.insert(userID).inserted else { continue }
            if let user = try? await client.activityUser(id: userID) {
                names[userID.lowercased()] = user.name
            } else if Task.isCancelled {
                lookedUpUsers.remove(userID)
            }
        }
    }
}

private struct AdministrationActivityDetail: View {
    let entry: AdministrationActivityEntry
    let name: String?
    let session: ServerSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Entry") {
                    if !entry.name.isEmpty { Text(entry.name) }
                    if let overview = entry.overview, !overview.isEmpty {
                        Text(overview)
                    } else if let overview = entry.shortOverview, !overview.isEmpty {
                        Text(overview)
                    }
                    LabeledContent("Level", value: entry.severity.rawValue)
                    if let type = entry.type, !type.isEmpty { LabeledContent("Type", value: type) }
                    if let name { LabeledContent("User", value: name) }
                    if let date = entry.date {
                        LabeledContent("Date") { Text(date, format: .dateTime.year().month().day().hour().minute()) }
                    }
                }
                if let itemID = entry.itemID {
                    NavigationLink("Media Details") { AdministrationActivityMedia(server: MediaServer(session: session), id: itemID) }
                }
            }
            .navigationTitle("Activity Entry")
            .toolbar { ToolbarItem { Button("Done") { dismiss() } } }
        }
    }
}

private struct AdministrationActivityMedia: View {
    let server: MediaServer
    let id: String
    @State private var item: MediaItem?
    @State private var failure: String?
    @State private var retryCount = 0

    var body: some View {
        Group {
            if let item {
                List {
                    if !item.metadata.isEmpty { Text(item.metadata) }
                    if let overview = item.overview, !overview.isEmpty { Text(overview) }
                    LabeledContent("Type", value: item.type)
                }
            } else if let failure {
                ContentUnavailableView {
                    Label("Media Unavailable", systemImage: "film")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Retry") { retryCount += 1 }
                }
            } else {
                ProgressView("Loading Media")
            }
        }
        .navigationTitle(item?.name ?? "Media Details")
        .task(id: retryCount) {
            failure = nil
            do {
                item = try await server.item(id)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

#if os(iOS)
private struct AdministrationActivityDates: View {
    @State private var start: Date
    @State private var end: Date
    @Environment(\.dismiss) private var dismiss
    let apply: (Date, Date) -> Void

    init(start: Date?, end: Date?, apply: @escaping (Date, Date) -> Void) {
        let today = Calendar.current.startOfDay(for: .now)
        _start = State(initialValue: start ?? today)
        _end = State(initialValue: end.map { Calendar.current.startOfDay(for: $0) } ?? today)
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("From", selection: $start, in: ...end, displayedComponents: .date)
                DatePicker("Through", selection: $end, in: start..., displayedComponents: .date)
            }
            .navigationTitle("Date Range")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Apply", action: applyDays) }
            }
        }
    }

    private func applyDays() {
        let calendar = Calendar.current
        let firstDay = calendar.startOfDay(for: start)
        let lastDay = calendar.startOfDay(for: end)
        let followingDay = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
        apply(firstDay, followingDay.addingTimeInterval(-1))
        dismiss()
    }
}
#endif
