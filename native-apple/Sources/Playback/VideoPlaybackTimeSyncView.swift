#if os(iOS)
import SwiftUI

struct VideoPlaybackTimeSyncView: View {
    private enum Action {
        case read, preview, publish(MoonbaseVideoTimePublication)
    }

    let accounts: Accounts
    let context: MoonbaseFeatureContext
    let profileRevision: UUID

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(VideoPlaybackTimePreferences.storageKey) private var layoutData = Data()
    @AppStorage(VideoTimelineSyncPreferences.storageKey) private var syncData = Data()

    @State private var available: Bool?
    @State private var probe = UUID()
    @State private var work: Task<Void, Never>?
    @State private var approval: MoonbaseVideoTimePublication?
    @State private var status: LocalizedStringResource?
    @State private var error: String?

    private var isCurrent: Bool {
        scenePhase == .active && !kidsModePolicy.enabled && !accounts.kidsMode.isEnabled
            && accounts.activeProfileRevision == profileRevision
            && accounts.featureMoonbaseContext(for: accounts.active) == context
    }

    private var profileID: String { context.session.accountID }
    private var layout: VideoPlaybackTimeLayout { VideoPlaybackTimePreferences(data: layoutData).layout(for: profileID) }
    private var client: MoonbaseHomeSettingsClient {
        MoonbaseHomeSettingsClient(server: MediaServer(session: context.session), companion: context.companion)
    }

    private var enabled: Binding<Bool> {
        Binding {
            VideoTimelineSyncPreferences(data: syncData).isEnabled(for: context)
        } set: { enabled in
            guard isCurrent, available == true else { return }
            var preferences = VideoTimelineSyncPreferences(data: syncData)
            preferences.setEnabled(enabled, for: context)
            syncData = preferences.data
            status = nil
            if !enabled {
                approval = nil
                work?.cancel()
            }
        }
    }

    var body: some View {
        Form {
            if available == true, isCurrent {
                syncControls
            } else {
                Section {
                    if available == nil && isCurrent {
                        ProgressView("Checking Moonbase…")
                    } else {
                        Text("Video Timeline Sync Unavailable").foregroundStyle(.secondary)
                        if isCurrent { Button("Check Again") { probe = UUID() } }
                    }
                }
            }
        }
        .navigationTitle("Video Timeline Sync")
        .task(id: isCurrent ? probe : nil) {
            guard isCurrent else { return }
            available = nil
            let supported = (try? await client.supportsPlaybackTimeSync()) == true
            guard isCurrent, !Task.isCancelled else { return }
            available = supported
        }
        .onChange(of: isCurrent) { _, current in
            if !current {
                approval = nil
                work?.cancel()
            }
        }
        .onDisappear { work?.cancel() }
        .alert("Publish Video Timeline Labels?", isPresented: Binding(get: { approval != nil },
                                                                    set: { if !$0 { approval = nil } }),
               presenting: approval) { approved in
            Button("Cancel", role: .cancel) {}
            Button("Publish") { sync(.publish(approved)) }
        } message: { approved in
            Text(confirmation(for: approved.changes))
        }
        .alert("Couldn’t Sync Video Timeline Labels", isPresented: Binding(get: { error != nil },
                                                                        set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var syncControls: some View {
        Section {
            Toggle("Sync with Moonbase", isOn: enabled)
                .accessibilityIdentifier("settings.videoTimeline.sync.enabled")
            if enabled.wrappedValue {
                Button("Import from Moonbase", systemImage: "arrow.down") { sync(.read) }
                    .disabled(work != nil)
                    .accessibilityIdentifier("settings.videoTimeline.sync.import")
                Button("Publish to Moonbase", systemImage: "arrow.up") { sync(.preview) }
                    .disabled(work != nil)
                    .accessibilityIdentifier("settings.videoTimeline.sync.publish")
                if work != nil {
                    ProgressView("Syncing Video Timeline Labels…")
                } else if let status {
                    Text(status).foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Import or publish Video Timeline labels for your Moonbase mobile profile.")
        }
    }

    private func sync(_ action: Action) {
        guard work == nil, isCurrent, available == true, enabled.wrappedValue else { return }
        let starting = layout
        let choices = MoonbaseVideoTimeChoices(layout: starting)
        if case .publish(let approved) = action, approved.localChoices != choices { return }
        let canSync = {
            isCurrent && available == true && enabled.wrappedValue && MoonbaseVideoTimeChoices(layout: layout) == choices
        }
        status = nil
        work = Task {
            defer { work = nil }
            do {
                switch action {
                case .read:
                    let incoming = try await client.readVideoPlaybackTime(canSync: canSync)
                    guard !Task.isCancelled, canSync() else { return }
                    guard !incoming.slots.isEmpty else {
                        status = "Moonbase has no Video Timeline labels to import."
                        return
                    }
                    var preferences = VideoPlaybackTimePreferences(data: layoutData)
                    var updated = preferences.layout(for: profileID)
                    incoming.apply(to: &updated)
                    preferences.set(updated, for: profileID)
                    layoutData = preferences.data
                    status = "Imported from Moonbase."
                case .preview:
                    let planned = try await client.prepareVideoPlaybackTime(starting, canSync: canSync)
                    guard !Task.isCancelled, canSync() else { return }
                    if planned.changes.slots.isEmpty { status = "No supported label changes to publish." }
                    else { approval = planned }
                case .publish(let approved):
                    try await client.publishVideoPlaybackTime(approved, canSync: canSync)
                    guard !Task.isCancelled, canSync() else { return }
                    status = "Published to Moonbase."
                }
            } catch where !Task.isCancelled && canSync() && !(error is CancellationError) {
                self.error = error.localizedDescription
            } catch {}
        }
    }

    private func confirmation(for choices: MoonbaseVideoTimeChoices) -> String {
        VideoPlaybackTimeLayout.Position.allCases.compactMap { position in
            guard let choice = choices.slots[position] else { return nil }
            return "\(String(localized: position.syncTitle)) · \(String(localized: choice.title))"
        }.joined(separator: "\n")
    }
}

private extension VideoPlaybackTimeLayout.Position {
    var syncTitle: LocalizedStringResource {
        switch self {
        case .aboveLeft: "Above bar, left"
        case .aboveCenter: "Above bar, center"
        case .aboveRight: "Above bar, right"
        case .belowLeft: "Below bar, left"
        case .belowCenter: "Below bar, center"
        case .belowRight: "Below bar, right"
        }
    }
}
#endif
