import Foundation
import SwiftUI

enum JellyfinBackupsError: Error, Equatable {
    case unavailable, archiveMissing, invalidSelection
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

    init(session: ServerSession, send: (@Sendable (URLRequest) async throws -> Data)? = nil) {
        self.session = session
        administration = ServerAdministrationClient(session: session, send: send)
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
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    state = .loading
                    revision += 1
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
                            isCurrent: { @MainActor @Sendable in isCurrent() }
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

private struct AdministrationBackupManifestView: View {
    let client: JellyfinBackupsClient
    let inventory: JellyfinBackupInventory
    let archive: JellyfinBackupInventory.Archive
    let isCurrent: ServerAdministrationClient.CurrentScope
    @State private var state: BackupReadState<String?> = .loading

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

private enum BackupReadState<Value> {
    case loading, loaded(Value), failed(Error)
}
