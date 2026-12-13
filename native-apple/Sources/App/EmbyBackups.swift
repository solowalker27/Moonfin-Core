import Foundation
import SwiftUI

enum EmbyBackupInventoryError: Error, Equatable {
    case unsupportedProvider, pluginUnavailable
}

enum EmbyBackupTaskError: LocalizedError, Equatable {
    case taskChanged, alreadyRunning

    var errorDescription: String? {
        switch self {
        case .taskChanged: "Emby’s backup task changed. Refresh Backups and try again."
        case .alreadyRunning: "Emby’s backup task is already running or stopping."
        }
    }
}

enum EmbyBackupRestoreError: LocalizedError, Equatable {
    case archiveChanged

    var errorDescription: String? {
        "The available Emby backups changed. Refresh Backups and review the archive again."
    }
}

private enum EmbyBackupTaskState: String {
    case idle, running, cancelling
}

private extension AdministrationTask {
    var embyBackupState: EmbyBackupTaskState? {
        state.flatMap { EmbyBackupTaskState(rawValue: $0.lowercased()) }
    }
}

struct EmbyBackupInventory: Decodable, Sendable {
    struct FullBackup: Decodable, Equatable, Sendable {
        let name: String?
        let createdAt: Date?
        let serverVersion: String?
        let canRestore: Bool

        private enum CodingKeys: String, CodingKey {
            case name = "Name", createdAt = "DateCreated", serverVersion = "ServerVersion", canRestore = "CanRestore"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            name = try? fields.decode(String.self, forKey: .name)
            createdAt = EmbyBackupInventory.date(try? fields.decode(String.self, forKey: .createdAt))
            let version = try? fields.decode(String.self, forKey: .serverVersion)
            serverVersion = version?.isEmpty == false ? version : nil
            canRestore = (try? fields.decode(Bool.self, forKey: .canRestore)) == true
        }
    }

    struct DatabaseBackup: Decodable, Equatable, Sendable {
        let name: String
        let createdAt: Date?

        private enum CodingKeys: String, CodingKey {
            case name = "Name", createdAt = "DateCreated"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            name = try fields.decode(String.self, forKey: .name)
            createdAt = EmbyBackupInventory.date(try? fields.decode(String.self, forKey: .createdAt))
        }
    }

    private struct DatabaseEntry: Decodable {
        let backup: DatabaseBackup?

        init(from decoder: Decoder) {
            backup = try? DatabaseBackup(from: decoder)
        }
    }

    let full: FullBackup?
    let database: [DatabaseBackup]

    private enum CodingKeys: String, CodingKey {
        case full = "FullBackupInfo", database = "LightBackups"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if let archive = try? fields.decode(FullBackup.self, forKey: .full),
           archive.createdAt != nil || archive.serverVersion != nil {
            full = archive
        } else {
            full = nil
        }
        let entries = (try? fields.decode([DatabaseEntry].self, forKey: .database)) ?? []
        database = entries.compactMap(\.backup).filter { !$0.name.isEmpty }
    }

    private static func date(_ value: String?) -> Date? {
        guard let value, let year = Int(value.prefix(4)), year > 1 else { return nil }
        return parseAdministrationDate(value)
    }
}

enum EmbyBackupRestoreChoice: Identifiable, Sendable {
    case full(EmbyBackupInventory.FullBackup)
    case database(full: EmbyBackupInventory.FullBackup, archive: EmbyBackupInventory.DatabaseBackup)

    var id: String { databaseName.map { "database:\($0)" } ?? "full" }
    var title: String { databaseName ?? "Current Full Backup" }

    var full: EmbyBackupInventory.FullBackup {
        switch self {
        case .full(let full), .database(let full, _): full
        }
    }

    var databaseName: String? {
        if case .database(_, let archive) = self { return archive.name }
        return nil
    }

    func matches(_ inventory: EmbyBackupInventory) -> Bool {
        guard full.canRestore, inventory.full == full else { return false }
        if case .database(_, let archive) = self {
            return inventory.database.filter { $0.name == archive.name } == [archive]
        }
        return true
    }
}

private struct EmbyBackupRestoreRequest: Encodable {
    let restoreServerID: Bool
    let databaseName: String?

    private enum CodingKeys: String, CodingKey {
        case restoreServerID = "RestoreServerId", databaseName = "UseFiles"
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(restoreServerID, forKey: .restoreServerID)
        if let databaseName {
            try fields.encode(databaseName, forKey: .databaseName)
        } else {
            try fields.encodeNil(forKey: .databaseName)
        }
    }
}

extension ServerAdministrationClient {
    private static let embyBackupTaskKey = "EmbyServerBackup"

    func embyBackupInventory(isCurrent: @escaping CurrentScope) async throws -> EmbyBackupInventory {
        guard providerKind == .emby else { throw EmbyBackupInventoryError.unsupportedProvider }
        let data = try await administrationRequest(
            path: ["BackupRestore", "BackupInfo"], isCurrent: isCurrent,
            notFoundError: EmbyBackupInventoryError.pluginUnavailable
        )
        return try JSONDecoder().decode(EmbyBackupInventory.self, from: data)
    }

    func embyBackupTask(isCurrent: @escaping CurrentScope) async throws -> AdministrationTask? {
        guard isEmby else { throw EmbyBackupInventoryError.unsupportedProvider }
        let data = try await administrationRequest(path: ["ScheduledTasks"], isCurrent: isCurrent)
        let tasks = try JSONDecoder().decode([AdministrationTask].self, from: data)
        let matches = tasks.filter { $0.key == Self.embyBackupTaskKey && !$0.id.isEmpty }
        return matches.count == 1 ? matches.first : nil
    }

    func embyBackupTask(id: String, isCurrent: @escaping CurrentScope) async throws -> AdministrationTask {
        guard isEmby else { throw EmbyBackupInventoryError.unsupportedProvider }
        guard !id.isEmpty else { throw EmbyBackupTaskError.taskChanged }
        let data = try await administrationRequest(path: ["ScheduledTasks", id], isCurrent: isCurrent,
                                                    notFoundError: EmbyBackupTaskError.taskChanged)
        let task = try JSONDecoder().decode(AdministrationTask.self, from: data)
        guard task.id == id, task.key == Self.embyBackupTaskKey, task.embyBackupState != nil else {
            throw EmbyBackupTaskError.taskChanged
        }
        return task
    }

    func startEmbyBackup(taskID: String, isCurrent: @escaping CurrentScope) async throws {
        let task = try await embyBackupTask(id: taskID, isCurrent: isCurrent)
        guard task.embyBackupState == .idle else { throw EmbyBackupTaskError.alreadyRunning }
        _ = try await administrationRequest(path: ["ScheduledTasks", "Running", taskID], method: "POST",
                                            isCurrent: isCurrent, notFoundError: EmbyBackupTaskError.taskChanged)
    }

    func restoreEmbyBackup(_ choice: EmbyBackupRestoreChoice, restoreServerID: Bool,
                           isCurrent: @escaping CurrentScope) async throws {
        let inventory = try await embyBackupInventory(isCurrent: isCurrent)
        guard choice.matches(inventory) else { throw EmbyBackupRestoreError.archiveChanged }
        let payload = try JSONEncoder().encode(EmbyBackupRestoreRequest(restoreServerID: restoreServerID,
                                                                      databaseName: choice.databaseName))
        _ = try await administrationRequest(path: ["BackupRestore", "Restore"], method: "POST", body: payload,
                                            contentType: "application/json", isCurrent: isCurrent,
                                            timeout: 180, includeServerMessage: true)
    }
}

struct AdministrationEmbyBackupsView: View {
    private enum LoadState {
        case loading, loaded(EmbyBackupInventory), pluginUnavailable, failed(Error)
    }

    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope
    @State private var state = LoadState.loading
    @State private var revision = 0
    @State private var backupTask: AdministrationTask?
    @State private var confirmation = false
    @State private var backupRun: Task<Void, Never>?
    @State private var backupError: String?
    @State private var selectedRestore: EmbyBackupRestoreChoice?

    var body: some View {
        List {
            if isCurrent() {
                switch state {
                case .loading:
                    ProgressView("Loading Backups…")
                case .loaded(let inventory):
                    if let backupTask { backupControls(backupTask) }
                    archives(inventory)
                case .pluginUnavailable:
                    ContentUnavailableView {
                        Label("Backup & Restore Plugin Unavailable", systemImage: "archivebox")
                    } description: {
                        Text("Emby Backups uses the Backup & Restore plugin, an Emby Premiere feature.")
                    } actions: {
                        NavigationLink("Plugins") { AdministrationPluginsView(client: client) }
                            .accessibilityIdentifier("admin.emby.backups.plugins")
                    }
                case .failed(let error):
                    ContentUnavailableView {
                        Label("Failed to Load Backups", systemImage: "exclamationmark.circle")
                    } description: {
                        Text(error.localizedDescription)
                    } actions: {
                        Button("Retry", action: refresh)
                    }
                }
            }
        }
        .navigationTitle("Backups")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
                    .disabled(!isCurrent() || backupRun != nil)
            }
        }
        .alert("Create Emby Backup?", isPresented: $confirmation, presenting: backupTask) { task in
            Button("Cancel", role: .cancel) {}
            Button("Back Up Now") { startBackup(id: task.id) }
        } message: { _ in
            Text("Emby will run its backup task using the backup folder and options configured on this server.")
        }
        .alert("Backup Task", isPresented: Binding(get: { backupError != nil }, set: { if !$0 { backupError = nil } })) {
            Button("OK", role: .cancel) { backupError = nil }
        } message: {
            Text(backupError ?? "")
        }
        .sheet(item: $selectedRestore) { choice in
            AdministrationEmbyRestoreView(client: client, choice: choice, isCurrent: isCurrent)
        }
        .task(id: revision) { await load(revision: revision) }
        .onDisappear { backupRun?.cancel() }
    }

    private func backupControls(_ task: AdministrationTask) -> some View {
        Section("Backup Task") {
            if backupRun != nil {
                ProgressView("Backing Up…")
            } else if let state = task.state, task.embyBackupState != .idle {
                LabeledContent("Status", value: state)
            }
            Button("Back Up Now", systemImage: "archivebox") { confirmation = true }
                .disabled(backupRun != nil || task.embyBackupState != .idle)
                .accessibilityIdentifier("admin.emby.backups.create")
            if let status = task.lastStatus, status != "Completed" {
                Label(task.lastError ?? status, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private func archives(_ inventory: EmbyBackupInventory) -> some View {
        Section("Full Backup") {
            if let full = inventory.full {
                VStack(alignment: .leading, spacing: 4) {
                    if let name = full.name, !name.isEmpty { Text(name) }
                    if let date = full.createdAt { backupDate(date) }
                    if let version = full.serverVersion {
                        Text("Server version \(version)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("admin.emby.backups.full")
                if full.canRestore {
                    Button("Restore Full Backup", systemImage: "arrow.counterclockwise") {
                        selectedRestore = .full(full)
                    }
                    .disabled(backupRun != nil)
                    .accessibilityIdentifier("admin.emby.backups.restore.full")
                }
            } else {
                ContentUnavailableView("No backups found", systemImage: "archivebox")
            }
        }
        if !inventory.database.isEmpty {
            let names = Dictionary(grouping: inventory.database, by: \.name)
            Section("Database Backups") {
                ForEach(inventory.database.indices, id: \.self) { index in
                    let backup = inventory.database[index]
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(backup.name)
                            if let date = backup.createdAt { backupDate(date) }
                        }
                        if let full = inventory.full, full.canRestore, names[backup.name]?.count == 1 {
                            Spacer()
                            Button("Restore") { selectedRestore = .database(full: full, archive: backup) }
                                .buttonStyle(.borderless)
                                .disabled(backupRun != nil)
                                .accessibilityLabel("Restore \(backup.name)")
                                .accessibilityIdentifier("admin.emby.backups.restore.database.\(backup.name)")
                        }
                    }
                }
            }
        }
    }

    private func backupDate(_ date: Date) -> some View {
        Text(date, format: .dateTime.year().month().day().hour().minute())
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func refresh() {
        guard isCurrent(), backupRun == nil else { return }
        backupTask = nil
        state = .loading
        revision += 1
    }

    private func load(revision requested: Int, completedTask: AdministrationTask? = nil) async {
        do {
            let inventory = try await client.embyBackupInventory(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), revision == requested else { return }
            state = .loaded(inventory)
            if let completedTask {
                backupTask = completedTask
                return
            }
            let discovered = try? await client.embyBackupTask(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), revision == requested else { return }
            backupTask = discovered
        } catch {
            guard !Task.isCancelled, isCurrent(), revision == requested else { return }
            backupTask = nil
            state = (error as? EmbyBackupInventoryError) == .pluginUnavailable ? .pluginUnavailable : .failed(error)
        }
    }

    private func startBackup(id: String) {
        guard isCurrent(), backupRun == nil, backupTask?.id == id, backupTask?.embyBackupState == .idle else { return }
        backupRun = Task { await runBackup(id: id) }
    }

    private func runBackup(id: String) async {
        defer { backupRun = nil }
        do {
            try await client.startEmbyBackup(taskID: id, isCurrent: isCurrent)
            var observed: AdministrationTask
            repeat {
                try await Task.sleep(for: .seconds(2))
                observed = try await client.embyBackupTask(id: id, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
            } while observed.embyBackupState != .idle
            await load(revision: revision, completedTask: observed)
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            backupError = error.localizedDescription
            let latest = try? await client.embyBackupTask(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            backupTask = latest
        }
    }
}

private struct AdministrationEmbyRestoreView: View {
    private enum Phase {
        case confirming, restoring, accepted, failed(String)
    }

    let client: ServerAdministrationClient
    let choice: EmbyBackupRestoreChoice
    let isCurrent: ServerAdministrationClient.CurrentScope
    @Environment(\.dismiss) private var dismiss
    @State private var restoreServerID = true
    @State private var phase = Phase.confirming
    @State private var operation: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                if isCurrent() {
                    switch phase {
                    case .confirming:
                        confirmation
                    case .restoring:
                        ProgressView("Sending Restore Request…")
                    case .accepted:
                        ContentUnavailableView {
                            Label("Emby accepted the restore", systemImage: "checkmark.circle")
                        } description: {
                            Text("Reconnect after Emby restarts. If it doesn’t restart, start the server manually.")
                        }
                    case .failed(let message):
                        ContentUnavailableView {
                            Label("Couldn’t Confirm Restore", systemImage: "exclamationmark.circle")
                        } description: {
                            Text(message)
                        }
                    }
                }
            }
            .navigationTitle("Restore Emby Backup")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if case .confirming = phase {
                        Button("Cancel") { dismiss() }
                            .accessibilityIdentifier("admin.emby.backups.restore.cancel")
                    } else if operation == nil || !isCurrent() {
                        Button("Done") { dismiss() }
                            .accessibilityIdentifier("admin.emby.backups.restore.done")
                    }
                }
            }
        }
        .interactiveDismissDisabled(operation != nil && isCurrent())
        .onDisappear { operation?.cancel() }
    }

    private var confirmation: some View {
        Group {
            Section {
                Text(choice.title).font(.headline)
                if let date = choice.full.createdAt {
                    LabeledContent("Full Backup Date") { Text(date, format: .dateTime.year().month().day().hour().minute()) }
                }
                Text("Restoring replaces this server’s libraries, settings, users and passwords. Emby shuts down during the restore.")
                if choice.databaseName != nil {
                    Text("Emby combines this database snapshot with the current full backup.")
                }
            }
            Section {
                Toggle("Restore Server ID", isOn: $restoreServerID)
                    .accessibilityIdentifier("admin.emby.backups.restore.serverID")
            } footer: {
                Text("Turn this off when restoring the same backup to more than one server.")
            }
            Button("Restore Backup", role: .destructive, action: restore)
                .accessibilityIdentifier("admin.emby.backups.restore.confirm")
        }
    }

    private func restore() {
        guard isCurrent(), operation == nil, case .confirming = phase else { return }
        let includeServerID = restoreServerID
        phase = .restoring
        operation = Task {
            defer { operation = nil }
            do {
                try await client.restoreEmbyBackup(choice, restoreServerID: includeServerID, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                phase = .accepted
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }
}
