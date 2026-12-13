import Foundation
import SwiftUI

enum JellyfinBackupsError: Error, Equatable {
    case unavailable, archiveMissing, invalidSelection
}

struct JellyfinBackupOptions: Encodable, Sendable {
    let database = true
    var metadata = false
    var subtitles = false
    var trickplay = false

    private enum CodingKeys: String, CodingKey {
        case database = "Database", metadata = "Metadata", subtitles = "Subtitles", trickplay = "Trickplay"
    }
}

struct JellyfinBackupInventory: Sendable {
    struct Archive: Decodable, Equatable, Sendable {
        let path: String?
        let createdAt: Date?

        var name: String? {
            path?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        }

        private enum CodingKeys: String, CodingKey {
            case path = "Path"
            case createdAt = "DateCreated"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            path = try? fields.decode(String.self, forKey: .path)
            if let value = try? fields.decode(String.self, forKey: .createdAt),
               let year = Int(value.prefix(4)), year > 1 {
                createdAt = parseAdministrationDate(value)
            } else {
                createdAt = nil
            }
        }
    }

    let archives: [Archive]
    fileprivate let session: ServerSession
}

struct JellyfinBackupsClient: Sendable {
    private let session: ServerSession
    private let administration: ServerAdministrationClient
    private let send: @Sendable (URLRequest) async throws -> Data

    init(session: ServerSession, send: (@Sendable (URLRequest) async throws -> Data)? = nil) {
        let server = MediaServer(session: session)
        let transport: @Sendable (URLRequest) async throws -> Data = send ?? { try await server.send($0) }
        self.session = session
        self.send = transport
        administration = ServerAdministrationClient(session: session, send: transport)
    }

    func inventory(isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> JellyfinBackupInventory {
        guard session.kind == .jellyfin else { throw JellyfinBackupsError.unavailable }
        let data = try await administration.administrationRequest(
            path: ["Backup"], isCurrent: isCurrent, notFoundError: JellyfinBackupsError.unavailable
        )
        let archives = try JSONDecoder().decode([JellyfinBackupInventory.Archive].self, from: data)
        let sorted = archives.sorted { left, right in
            guard let leftDate = left.createdAt else { return false }
            guard let rightDate = right.createdAt else { return true }
            return leftDate > rightDate
        }
        return JellyfinBackupInventory(archives: sorted, session: session)
    }

    func runningTasks(isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> [String] {
        guard session.kind == .jellyfin else { throw JellyfinBackupsError.unavailable }
        do {
            let data = try await administration.administrationRequest(
                path: ["ScheduledTasks"], query: [URLQueryItem(name: "isHidden", value: "false")], isCurrent: isCurrent
            )
            return try JSONDecoder().decode([AdministrationTask].self, from: data).compactMap { task in
                guard let state = task.state, state.caseInsensitiveCompare("Idle") != .orderedSame else { return nil }
                return task.name
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch MediaServerError.http(let status) where status == 401 || status == 403 {
            throw MediaServerError.http(status)
        } catch {
            // Older task endpoints may be unavailable. Creation still performs its own administrator check.
            return []
        }
    }

    func create(options: JellyfinBackupOptions, isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws {
        guard session.kind == .jellyfin else { throw JellyfinBackupsError.unavailable }
        // Stock Jellyfin responds after the archive is written, including on large libraries.
        _ = try await administration.administrationRequest(
            path: ["Backup", "Create"], method: "POST", body: JSONEncoder().encode(options), isCurrent: isCurrent,
            notFoundError: JellyfinBackupsError.unavailable, timeout: 12 * 60 * 60
        )
    }

    func restore(
        archive: JellyfinBackupInventory.Archive,
        in inventory: JellyfinBackupInventory,
        isCurrent: @escaping ServerAdministrationClient.CurrentScope
    ) async throws {
        guard session.kind == .jellyfin else { throw JellyfinBackupsError.unavailable }
        guard inventory.session == session, let selectedPath = archive.path, !selectedPath.isEmpty,
              let path = inventory.archives.first(where: {
                  $0.createdAt == archive.createdAt && $0.path?.utf8.elementsEqual(selectedPath.utf8) == true
              })?.path else {
            throw JellyfinBackupsError.invalidSelection
        }
        let body = try JSONEncoder().encode(["ArchiveFileName": path])
        _ = try await administration.administrationRequest(
            path: ["Backup", "Restore"], method: "POST", body: body, isCurrent: isCurrent,
            notFoundError: JellyfinBackupsError.archiveMissing
        )
    }

    func waitForServer(
        isCurrent: @escaping ServerAdministrationClient.CurrentScope,
        retryInterval: Duration = .seconds(10)
    ) async throws {
        guard session.kind == .jellyfin else { throw JellyfinBackupsError.unavailable }
        struct PublicInfo: Decodable {
            let version: String
            enum CodingKeys: String, CodingKey { case version = "Version" }
        }
        var request = try MediaServer(session: session).request(path: ["System", "Info", "Public"])
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        while true {
            guard await isCurrent() else { throw CancellationError() }
            try await Task.sleep(for: retryInterval)
            guard await isCurrent() else { throw CancellationError() }
            let response = try? await send(request)
            try Task.checkCancellation()
            guard await isCurrent() else { throw CancellationError() }
            if let response, let info = try? JSONDecoder().decode(PublicInfo.self, from: response), !info.version.isEmpty {
                return
            }
        }
    }

    func manifest(
        for archive: JellyfinBackupInventory.Archive,
        in inventory: JellyfinBackupInventory,
        isCurrent: @escaping ServerAdministrationClient.CurrentScope
    ) async throws -> String? {
        guard session.kind == .jellyfin else { throw JellyfinBackupsError.unavailable }
        guard inventory.session == session,
              let path = inventory.archives.first(where: { $0 == archive })?.path,
              !path.isEmpty else {
            throw JellyfinBackupsError.invalidSelection
        }
        let data = try await administration.administrationRequest(
            path: ["Backup", "Manifest"], query: [URLQueryItem(name: "path", value: path)],
            isCurrent: isCurrent, notFoundError: JellyfinBackupsError.archiveMissing
        )
        guard !data.isEmpty else { return nil }
        guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        let formatted = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: formatted, as: UTF8.self)
    }
}

struct AdministrationBackupsView: View {
    let client: JellyfinBackupsClient
    let isCurrent: ServerAdministrationClient.CurrentScope
    @State private var state: BackupReadState<JellyfinBackupInventory> = .loading
    @State private var revision = 0
    @State private var showsCreation = false

    var body: some View {
        List {
            if isCurrent() {
                switch state {
                case .loading:
                    ProgressView("Loading Backups…")
                case .loaded(let inventory):
                    archives(inventory)
                case .failed(let error):
                    if (error as? JellyfinBackupsError) == .unavailable {
                        ContentUnavailableView("Backups are not available on this server build.", systemImage: "archivebox")
                    } else {
                        ContentUnavailableView("Failed to load backups", systemImage: "exclamationmark.circle",
                                               description: Text(error.localizedDescription))
                    }
                }
            }
        }
        .navigationTitle("Backups")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if isCurrent(), case .loaded = state {
                    Button("Create Backup", systemImage: "plus") { showsCreation = true }
                        .accessibilityIdentifier("admin.backups.create")
                }
                Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
            }
        }
        .sheet(isPresented: $showsCreation) {
            if isCurrent() {
                AdministrationBackupCreationView(client: client, isCurrent: isCurrent) {
                    showsCreation = false
                    refresh()
                }
            }
        }
        .task(id: revision) {
            guard case .loading = state else { return }
            do {
                let inventory = try await client.inventory(isCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                state = .loaded(inventory)
            } catch {
                guard isCurrent(), !Task.isCancelled else { return }
                state = .failed(error)
            }
        }
    }

    private func refresh() {
        guard isCurrent() else { return }
        state = .loading
        revision += 1
    }

    @ViewBuilder
    private func archives(_ inventory: JellyfinBackupInventory) -> some View {
        if inventory.archives.isEmpty {
            ContentUnavailableView("No backups found", systemImage: "archivebox")
        } else {
            ForEach(inventory.archives.indices, id: \.self) { index in
                let archive = inventory.archives[index]
                if let path = archive.path, !path.isEmpty {
                    NavigationLink { [isCurrent] in
                        AdministrationBackupManifestView(
                            client: client, inventory: inventory, archive: archive,
                            isCurrent: { @MainActor @Sendable in isCurrent() }, onRestoreFinished: refresh
                        )
                    } label: {
                        archiveLabel(archive)
                    }
                    .accessibilityIdentifier("admin.backups.archive.\(path)")
                } else {
                    archiveLabel(archive)
                }
            }
        }
    }

    private func archiveLabel(_ archive: JellyfinBackupInventory.Archive) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let name = archive.name {
                Label(name, systemImage: "archivebox")
            } else {
                Label("Unnamed Backup", systemImage: "archivebox")
            }
            Group {
                if let date = archive.createdAt {
                    Text(date, format: .dateTime.year().month().day().hour().minute())
                } else {
                    Text("Unknown date")
                }
                if let path = archive.path, !path.isEmpty {
                    Text(path)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AdministrationBackupCreationView: View {
    let client: JellyfinBackupsClient
    let isCurrent: ServerAdministrationClient.CurrentScope
    let onCreated: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var options = JellyfinBackupOptions()
    @State private var operation: Task<Void, Never>?
    @State private var checkingTasks = false
    @State private var taskNames: [String] = []
    @State private var showsTaskWarning = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Database", value: "Always included")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Database")
                        .accessibilityValue("Always included")
                        .accessibilityIdentifier("admin.backups.create.database")
                    Toggle("Metadata", isOn: $options.metadata)
                        .accessibilityIdentifier("admin.backups.create.metadata")
                    Toggle("Subtitles", isOn: $options.subtitles)
                        .accessibilityIdentifier("admin.backups.create.subtitles")
                    Toggle("Trickplay", isOn: $options.trickplay)
                        .accessibilityIdentifier("admin.backups.create.trickplay")
                } footer: {
                    Text("Creating a backup can take a long time and affect server performance.")
                }
                .disabled(operation != nil || !isCurrent())

                if operation != nil {
                    if checkingTasks {
                        ProgressView("Checking Scheduled Tasks…")
                    } else {
                        ProgressView("Creating Backup…")
                    }
                }
            }
            .navigationTitle("Create Backup")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .accessibilityIdentifier("admin.backups.create.cancel")
                        .disabled(operation != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create Backup") { create(checkScheduledTasks: true) }
                        .accessibilityIdentifier("admin.backups.create.submit")
                        .disabled(operation != nil || !isCurrent())
                }
            }
            .alert("Scheduled Tasks Are Running", isPresented: $showsTaskWarning) {
                Button("Cancel", role: .cancel) {}
                Button("Create Backup") { create(checkScheduledTasks: false) }
            } message: {
                Text("These scheduled tasks are still running.\n\n\(taskNames.joined(separator: "\n"))")
            }
            .alert("Couldn’t Create Backup", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .interactiveDismissDisabled(operation != nil)
        .onDisappear { operation?.cancel() }
    }

    private func create(checkScheduledTasks: Bool) {
        guard operation == nil, isCurrent() else { return }
        let selected = options
        checkingTasks = checkScheduledTasks
        operation = Task {
            defer {
                operation = nil
                checkingTasks = false
            }
            do {
                if checkScheduledTasks {
                    let running = try await client.runningTasks(isCurrent: isCurrent)
                    guard isCurrent(), !Task.isCancelled else { return }
                    if !running.isEmpty {
                        taskNames = running
                        showsTaskWarning = true
                        return
                    }
                }
                checkingTasks = false
                try await client.create(options: selected, isCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                onCreated()
            } catch is CancellationError {
                return
            } catch {
                guard isCurrent(), !Task.isCancelled else { return }
                if (error as? JellyfinBackupsError) == .unavailable {
                    errorMessage = String(localized: "This Jellyfin build does not support backup creation.")
                } else if let network = error as? URLError, [.timedOut, .networkConnectionLost].contains(network.code) {
                    errorMessage = String(localized: "The server may still be creating the backup. Check Backups before trying again.")
                } else {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct AdministrationBackupManifestView: View {
    let client: JellyfinBackupsClient
    let inventory: JellyfinBackupInventory
    let archive: JellyfinBackupInventory.Archive
    let isCurrent: ServerAdministrationClient.CurrentScope
    let onRestoreFinished: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var state: BackupReadState<String?> = .loading
    @State private var showsRestore = false
    @State private var restoreAccepted = false
    @State private var returnsToBackups = false

    var body: some View {
        ScrollView {
            if isCurrent() {
                switch state {
                case .loading:
                    ProgressView("Loading Manifest…")
                case .loaded(let contents):
                    if let contents {
                        Text(contents)
                            .font(.system(.body, design: .monospaced))
                            #if os(iOS)
                            .textSelection(.enabled)
                            #endif
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("admin.backups.manifest")
                    } else {
                        ContentUnavailableView("No manifest found", systemImage: "doc")
                    }
                case .failed(let error):
                    if (error as? JellyfinBackupsError) == .archiveMissing {
                        ContentUnavailableView("The server could not find this backup archive.", systemImage: "archivebox")
                    } else {
                        ContentUnavailableView("Failed to load manifest", systemImage: "exclamationmark.circle",
                                               description: Text(error.localizedDescription))
                    }
                }
            }
        }
        .safeAreaPadding()
        .navigationTitle("Manifest")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if isCurrent(), !restoreAccepted, case .loaded = state {
                    Button("Restore Backup", systemImage: "clock.arrow.circlepath") { showsRestore = true }
                        .accessibilityIdentifier("admin.backups.restore")
                }
            }
        }
        .sheet(isPresented: $showsRestore, onDismiss: {
            if returnsToBackups {
                dismiss()
                onRestoreFinished()
            }
        }) {
            if isCurrent() {
                AdministrationBackupRestoreView(
                    client: client, inventory: inventory, archive: archive, isCurrent: isCurrent,
                    onAccepted: { restoreAccepted = true }, onDone: {
                        returnsToBackups = true
                        showsRestore = false
                    }
                )
            }
        }
        .task {
            do {
                let document = try await client.manifest(for: archive, in: inventory, isCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                state = .loaded(document)
            } catch {
                guard isCurrent(), !Task.isCancelled else { return }
                state = .failed(error)
            }
        }
    }
}

private struct AdministrationBackupRestoreView: View {
    private enum Phase { case confirmation, requesting, waiting, serverAvailable }

    let client: JellyfinBackupsClient
    let inventory: JellyfinBackupInventory
    let archive: JellyfinBackupInventory.Archive
    let isCurrent: ServerAdministrationClient.CurrentScope
    let onAccepted: () -> Void
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var phase = Phase.confirmation
    @State private var operation: Task<Void, Never>?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if isCurrent() {
                    switch phase {
                    case .confirmation:
                        Section("Backup Archive") {
                            Text(archive.name ?? String(localized: "Unnamed Backup"))
                            if let path = archive.path {
                                Text(path).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Section {
                            Text("Restoring will replace the current Jellyfin data with this backup.")
                            Text("Settings, users, and library data will be overwritten.")
                            Text("Jellyfin will restart automatically and be unavailable during the restore.")
                        }
                    case .requesting:
                        ProgressView("Requesting Restore…")
                    case .waiting:
                        ProgressView("Waiting for Jellyfin to restart…")
                    case .serverAvailable:
                        Label("Jellyfin is responding again", systemImage: "checkmark.circle")
                    }
                }
            }
            .navigationTitle("Restore Backup")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if phase == .confirmation {
                        Button("Cancel", role: .cancel) { dismiss() }
                            .accessibilityIdentifier("admin.backups.restore.cancel")
                    } else if phase == .waiting {
                        Button("Close", role: .cancel) { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if phase == .confirmation, isCurrent() {
                        Button("Restore Backup", role: .destructive, action: restore)
                            .accessibilityIdentifier("admin.backups.restore.confirm")
                    } else if phase == .serverAvailable {
                        Button("Done", action: onDone)
                            .accessibilityIdentifier("admin.backups.restore.done")
                    }
                }
            }
            .alert("Couldn’t Restore Backup", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .interactiveDismissDisabled(phase == .requesting || phase == .serverAvailable)
        .onDisappear { operation?.cancel() }
    }

    private func restore() {
        guard phase == .confirmation, operation == nil, isCurrent() else { return }
        phase = .requesting
        operation = Task {
            defer { operation = nil }
            do {
                try await client.restore(archive: archive, in: inventory, isCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                onAccepted()
                phase = .waiting
                try await client.waitForServer(isCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                phase = .serverAvailable
            } catch is CancellationError {
                return
            } catch {
                guard isCurrent(), !Task.isCancelled else { return }
                phase = .confirmation
                if (error as? JellyfinBackupsError) == .archiveMissing {
                    errorMessage = String(localized: "The server could not find this backup archive.")
                } else if let network = error as? URLError, [.timedOut, .networkConnectionLost].contains(network.code) {
                    errorMessage = String(localized: "Jellyfin may have received the restore request. Check the server before trying again.")
                } else {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

private enum BackupReadState<Value> {
    case loading, loaded(Value), failed(Error)
}
