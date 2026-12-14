import SwiftUI

struct HomeActivityGroupingSyncView: View {
    private enum Action {
        case read
        case preview
        case publish(MoonbaseActivityGroupingPublication)
    }

    let accounts: Accounts
    let context: MoonbaseFeatureContext
    let profileRevision: UUID

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()

    @State private var available: Bool?
    @State private var probe = UUID()
    @State private var work: Task<Void, Never>?
    @State private var approval: MoonbaseActivityGroupingPublication?
    @State private var status: LocalizedStringResource?
    @State private var error: String?

    private var isCurrent: Bool {
        scenePhase == .active && !kidsModePolicy.enabled && !accounts.kidsMode.isEnabled
            && accounts.activeProfileRevision == profileRevision
            && accounts.featureMoonbaseContext(for: accounts.active) == context
    }

    private var accountID: String { context.session.accountID }
    private var layout: HomeLayout { HomeLayout(data: layoutData) }
    private var client: MoonbaseHomeSettingsClient {
        MoonbaseHomeSettingsClient(server: MediaServer(session: context.session), companion: context.companion)
    }

    private var merge: Binding<Bool> {
        Binding {
            layout.mergesContinueWatchingAndNextUp(accountID: accountID)
        } set: { merged in
            guard isCurrent else { return }
            var updated = layout
            updated.setMergesContinueWatchingAndNextUp(merged, accountID: accountID)
            layoutData = updated.data
            status = nil
        }
    }

    private var enabled: Binding<Bool> {
        Binding {
            layout.syncsActivityGrouping(accountID: accountID)
        } set: { enabled in
            guard isCurrent, available == true else { return }
            var updated = layout
            updated.setSyncsActivityGrouping(enabled, accountID: accountID)
            layoutData = updated.data
            status = nil
            if !enabled {
                approval = nil
                work?.cancel()
            }
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Merge Continue Watching and Next Up", isOn: merge)
                    .disabled(!isCurrent || work != nil)
                    .accessibilityIdentifier("home.activity.sync.merge")
            }
            if isCurrent, available == true {
                syncControls
            } else {
                Section {
                    if available == nil && isCurrent {
                        ProgressView("Checking Moonbase…")
                    } else {
                        Text("Activity Grouping Sync Unavailable").foregroundStyle(.secondary)
                        if isCurrent { Button("Check Again") { probe = UUID() } }
                    }
                }
            }
        }
        .navigationTitle("Activity Grouping Sync")
        .task(id: isCurrent ? probe : nil) {
            guard isCurrent else { return }
            available = nil
            let supported = (try? await client.supportsSettingsSync()) == true
            guard !Task.isCancelled, isCurrent else { return }
            available = supported
        }
        .onChange(of: isCurrent) { _, current in
            if !current {
                approval = nil
                work?.cancel()
            }
        }
        .onDisappear { work?.cancel() }
        .alert("Publish Activity Grouping?", isPresented: Binding(get: { approval != nil }, set: {
            if !$0 { approval = nil }
        }), presenting: approval) { approved in
            Button("Cancel", role: .cancel) {}
            Button("Publish") { sync(.publish(approved)) }
        } message: { approved in
            let arrangement: LocalizedStringResource = approved.merged ? "One Row" : "Separate Rows"
            Text("Use \(Text(arrangement)) for Continue Watching and Next Up on this Moonbase device profile.")
        }
        .alert("Couldn’t Sync Activity Grouping", isPresented: Binding(get: { error != nil }, set: {
            if !$0 { error = nil }
        })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var syncControls: some View {
        Section {
            Toggle("Sync with Moonbase", isOn: enabled)
                .accessibilityIdentifier("home.activity.sync.enabled")
            if enabled.wrappedValue {
                Button("Import from Moonbase", systemImage: "arrow.down") { sync(.read) }
                    .disabled(work != nil)
                    .accessibilityIdentifier("home.activity.sync.import")
                Button("Publish to Moonbase", systemImage: "arrow.up") { sync(.preview) }
                    .disabled(work != nil)
                    .accessibilityIdentifier("home.activity.sync.publish")
                if work != nil {
                    ProgressView("Syncing Activity Grouping…")
                } else if let status {
                    Text(status).foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Import or publish how Continue Watching and Next Up are grouped on your Moonbase device profile.")
        }
    }

    private func sync(_ action: Action) {
        guard work == nil, isCurrent, available == true, enabled.wrappedValue else { return }
        let starting = merge.wrappedValue
        if case .publish(let approved) = action, approved.merged != starting { return }
        let canSync = {
            isCurrent && available == true && enabled.wrappedValue && merge.wrappedValue == starting
        }
        status = nil
        work = Task {
            defer { work = nil }
            do {
                switch action {
                case .read:
                    let remote = try await client.readActivityGrouping(canSync: canSync)
                    guard !Task.isCancelled, canSync() else { return }
                    if let remote {
                        merge.wrappedValue = remote
                        status = "Imported from Moonbase."
                    } else {
                        status = "Moonbase has no activity grouping setting to import."
                    }
                case .preview:
                    let reviewed = try await client.prepareActivityGrouping(starting, canSync: canSync)
                    guard !Task.isCancelled, canSync() else { return }
                    if let reviewed { approval = reviewed }
                    else { status = "Already matches Moonbase." }
                case .publish(let approved):
                    try await client.publishActivityGrouping(approved, canSync: canSync)
                    guard !Task.isCancelled, canSync() else { return }
                    status = "Published to Moonbase."
                }
            } catch where !Task.isCancelled && canSync() && !(error is CancellationError) {
                self.error = error.localizedDescription
            } catch {}
        }
    }
}
