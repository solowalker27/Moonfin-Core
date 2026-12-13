import Foundation
import SwiftUI

enum EmbyBackupInventoryError: Error, Equatable {
    case unsupportedProvider, pluginUnavailable
}

struct EmbyBackupInventory: Decodable, Sendable {
    struct FullBackup: Decodable, Sendable {
        let name: String?
        let createdAt: Date?
        let serverVersion: String?

        private enum CodingKeys: String, CodingKey {
            case name = "Name", createdAt = "DateCreated", serverVersion = "ServerVersion"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            name = try? fields.decode(String.self, forKey: .name)
            createdAt = EmbyBackupInventory.date(try? fields.decode(String.self, forKey: .createdAt))
            let version = try? fields.decode(String.self, forKey: .serverVersion)
            serverVersion = version?.isEmpty == false ? version : nil
        }
    }

    struct DatabaseBackup: Decodable, Sendable {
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

extension ServerAdministrationClient {
    func embyBackupInventory(isCurrent: @escaping CurrentScope) async throws -> EmbyBackupInventory {
        guard providerKind == .emby else { throw EmbyBackupInventoryError.unsupportedProvider }
        let data = try await administrationRequest(
            path: ["BackupRestore", "BackupInfo"], isCurrent: isCurrent,
            notFoundError: EmbyBackupInventoryError.pluginUnavailable
        )
        return try JSONDecoder().decode(EmbyBackupInventory.self, from: data)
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

    var body: some View {
        List {
            if isCurrent() {
                switch state {
                case .loading:
                    ProgressView("Loading Backups…")
                case .loaded(let inventory):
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
                    .disabled(!isCurrent())
            }
        }
        .task(id: revision) { await load(revision: revision) }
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
            } else {
                ContentUnavailableView("No backups found", systemImage: "archivebox")
            }
        }
        if !inventory.database.isEmpty {
            Section("Database Backups") {
                ForEach(inventory.database.indices, id: \.self) { index in
                    let backup = inventory.database[index]
                    VStack(alignment: .leading, spacing: 4) {
                        Text(backup.name)
                        if let date = backup.createdAt { backupDate(date) }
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
        guard isCurrent() else { return }
        state = .loading
        revision += 1
    }

    private func load(revision requested: Int) async {
        do {
            let inventory = try await client.embyBackupInventory(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), revision == requested else { return }
            state = .loaded(inventory)
        } catch {
            guard !Task.isCancelled, isCurrent(), revision == requested else { return }
            state = (error as? EmbyBackupInventoryError) == .pluginUnavailable ? .pluginUnavailable : .failed(error)
        }
    }
}
