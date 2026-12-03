import SwiftUI

struct ExternalHomeRowsFeature {
    let client: ExternalChartsClient
    let kinds: [ExternalHomeRow.Kind]
    let supportsSettingsSync: Bool
}

struct ExternalHomeRowsEditor: View {
    let accountID: String
    let feature: ExternalHomeRowsFeature?
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @State private var syncTask: Task<Void, Never>?
    @State private var syncResult: String?
    @State private var syncError: String?

    private var rows: [ExternalHomeRow] { HomeLayout(data: layoutData).externalRows(accountID: accountID) }

    var body: some View {
        List {
            if kidsModePolicy.allows(.requests) {
                if let feature, let kind = feature.kinds.first {
                    Section {
                        NavigationLink {
                            ExternalHomeRowForm(accountID: accountID, feature: feature, initialKind: kind)
                        } label: {
                            Label("Add External Row", systemImage: "plus")
                        }
                        .accessibilityIdentifier("home.external-rows.add")
                    }
                }
                if let feature, feature.supportsSettingsSync {
                    Section {
                        Button("Sync With Moonbase", systemImage: "arrow.triangle.2.circlepath") {
                            syncTask = Task { await synchronize(using: feature.client) }
                        }
                        .accessibilityIdentifier("home.external-rows.sync")
                        if syncTask != nil {
                            ProgressView("Syncing External Rows")
                        } else if let syncResult {
                            Text(syncResult).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if !rows.isEmpty {
                    Section("Saved Rows") {
                        ForEach(rows) { row in
                            NavigationLink {
                                ExternalHomeRowForm(accountID: accountID, feature: feature, initialKind: row.kind, existing: row)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(row.title)
                                    Text(LocalizedStringKey(row.kind.title)).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("home.external-rows.saved.\(row.id.uuidString.lowercased())")
                        }
                    }
                }
            }
        }
        .disabled(syncTask != nil)
        .navigationTitle("External Rows")
        .onDisappear { syncTask?.cancel() }
        .alert("Couldn’t Sync External Rows", isPresented: Binding(get: { syncError != nil }, set: { if !$0 { syncError = nil } })) {
            Button("OK", role: .cancel) { syncError = nil }
        } message: {
            Text(syncError ?? "")
        }
    }

    private func synchronize(using charts: ExternalChartsClient) async {
        defer { syncTask = nil }
        guard kidsModePolicy.allows(.requests), charts.server.session.accountID == accountID else { return }
        syncResult = nil
        let client = MoonbaseHomeSettingsClient(server: charts.server, companion: charts.companion)
        do {
            let result = try await client.synchronize(layout: HomeLayout(data: layoutData))
            guard !Task.isCancelled else { return }
            var layout = HomeLayout(data: layoutData)
            let imported = layout.importMoonbaseRows(result.incoming, accountID: accountID)
            layoutData = layout.data
            var messages: [String] = []
            if imported > 0 {
                messages.append(imported == 1 ? String(localized: "Imported 1 row.") : String(localized: "Imported \(imported) rows."))
            }
            if result.published > 0 {
                messages.append(result.published == 1 ? String(localized: "Published 1 new row.") :
                                String(localized: "Published \(result.published) new rows."))
            }
            if result.deferred {
                messages.append(String(localized: "Publishing needs an existing Moonbase layout for this device profile."))
            }
            syncResult = messages.isEmpty ? String(localized: "External rows are up to date.") : messages.joined(separator: " ")
        } catch where !Task.isCancelled {
            syncError = error.localizedDescription
        } catch {}
    }
}

private struct ExternalHomeRowForm: View {
    let accountID: String
    let feature: ExternalHomeRowsFeature?
    let existing: ExternalHomeRow?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @State private var draft: ExternalHomeRow.Draft
    @State private var validation: Task<Void, Never>?
    @State private var showsRemove = false
    @State private var error: String?

    init(accountID: String, feature: ExternalHomeRowsFeature?, initialKind: ExternalHomeRow.Kind,
         existing: ExternalHomeRow? = nil) {
        self.accountID = accountID
        self.feature = feature
        self.existing = existing
        _draft = State(initialValue: existing.map(ExternalHomeRow.Draft.init) ?? .init(kind: initialKind))
    }

    private var kinds: [ExternalHomeRow.Kind] {
        let available = feature?.kinds ?? []
        guard let existing, !available.contains(existing.kind) else { return available }
        return [existing.kind] + available
    }

    var body: some View {
        Form {
            Section {
                TextField("Row Name", text: $draft.title)
                    .accessibilityIdentifier("home.external-rows.title")
                Picker("Source", selection: $draft.kind) {
                    ForEach(kinds) { kind in Text(LocalizedStringKey(kind.title)).tag(kind) }
                }
                if draft.kind == .mdbListUser {
                    TextField("Username", text: $draft.username)
                        .accessibilityIdentifier("home.external-rows.username")
                }
                TextField(LocalizedStringKey(draft.kind.referenceTitle), text: $draft.reference)
                    .accessibilityIdentifier("home.external-rows.reference")
            }
            Section("Display") {
                Picker("Sort", selection: $draft.sort) {
                    ForEach(ExternalHomeRow.Sort.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
                }
                .onChange(of: draft.sort) { _, sort in
                    draft.order = sort == .title ? .ascending : .descending
                }
                if draft.sort.needsOrder {
                    Picker("Sort Order", selection: $draft.order) {
                        Text("Ascending").tag(ExternalHomeRow.Order.ascending)
                        Text("Descending").tag(ExternalHomeRow.Order.descending)
                    }
                }
                Toggle("Show User Ratings", isOn: $draft.showsUserRatings)
            }
            if validation != nil { ProgressView("Checking List") }
            if existing != nil {
                Button("Remove External Row", systemImage: "trash", role: .destructive) { showsRemove = true }
                    .accessibilityIdentifier("home.external-rows.remove")
            }
        }
        .disabled(validation != nil || !kidsModePolicy.allows(.requests))
        .navigationTitle(existing == nil ? "Add External Row" : "Edit External Row")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    validation = Task { await save() }
                }
                .accessibilityIdentifier("home.external-rows.save")
                .disabled(validation != nil || feature?.kinds.contains(draft.kind) != true || !kidsModePolicy.allows(.requests))
            }
        }
        .onChange(of: draft.kind) { _, _ in
            draft.reference = ""
            draft.username = ""
        }
        .onDisappear { validation?.cancel() }
        .alert("Couldn’t Validate Row", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        .alert("Remove External Row", isPresented: $showsRemove) {
            Button("Remove", role: .destructive, action: remove)
            Button("Cancel", role: .cancel) {}
        } message: {
            if let existing { Text("Remove \(existing.title) from Home?") }
        }
    }

    private func save() async {
        defer { validation = nil }
        guard let feature, feature.kinds.contains(draft.kind), kidsModePolicy.allows(.requests) else { return }
        do {
            let row = try draft.row(id: existing?.id ?? UUID())
            let location = ExternalChartLocation(locale)
            let titles = try await feature.client.load(chart: row.chart, region: location.region, language: location.language)
            guard !Task.isCancelled else { return }
            guard !titles.isEmpty else { throw ExternalHomeRow.ValidationError.empty }
            var layout = HomeLayout(data: layoutData)
            guard layout.saveExternalRow(row, replacing: existing, accountID: accountID) else {
                throw ExternalHomeRow.ValidationError.modified
            }
            layoutData = layout.data
            dismiss()
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
    }

    private func remove() {
        guard kidsModePolicy.allows(.requests), let existing else { return }
        var layout = HomeLayout(data: layoutData)
        layout.removeExternalRow(existing.id, accountID: accountID)
        layoutData = layout.data
        dismiss()
    }
}
