import SwiftUI

struct AdministrationEmbyConfiguredTuner: Sendable {
    let id: String
    let type: String
    let friendlyName: String
    let displaySource: String
    let accountID: String

    var isM3U: Bool { type == "m3u" }

    init?(values: [String: Any], accountID: String) {
        guard let id = values["Id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.id = id
        self.accountID = accountID
        type = values["Type"] as? String ?? ""
        friendlyName = (values["FriendlyName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        displaySource = administrationLiveTVDisplayLocation(
            (values["Url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

struct AdministrationEmbyTunerType: Identifiable, Sendable {
    let id: String
    let name: String
}

extension ServerAdministrationClient {
    func embyTunerInventory(isCurrent: @escaping CurrentScope = { true }) async throws -> [AdministrationEmbyConfiguredTuner] {
        try await embyTunerDocuments(isCurrent: isCurrent).compactMap {
            AdministrationEmbyConfiguredTuner(values: $0, accountID: currentAccountID)
        }
    }

    func embyTunerDocuments(isCurrent: @escaping CurrentScope) async throws -> [[String: Any]] {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        let data = try await administrationRequest(path: ["System", "Configuration", "livetv"], isCurrent: isCurrent,
                                                   cacheControl: "no-store")
        guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        guard let hosts = document["TunerHosts"], !(hosts is NSNull) else { return [] }
        guard let rows = hosts as? [Any] else { throw MediaServerError.invalidResponse }
        return rows.compactMap { $0 as? [String: Any] }
    }

    func embyAdvertisedTunerTypes(isCurrent: @escaping CurrentScope = { true }) async throws -> [AdministrationEmbyTunerType] {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        let data = try await administrationRequest(path: ["LiveTv", "TunerHosts", "Types"], isCurrent: isCurrent,
                                                   cacheControl: "no-store")
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw MediaServerError.invalidResponse
        }
        var seen: Set<String> = []
        return rows.compactMap { row in
            guard let values = row as? [String: Any], let id = values["Id"] as? String,
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, seen.insert(id).inserted else { return nil }
            let name = (values["Name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return AdministrationEmbyTunerType(id: id, name: name.isEmpty ? id : name)
        }
    }
}

private enum AdministrationEmbyTunerLoad<Value> {
    case loading
    case loaded(Value)
    case denied
    case failure(LocalizedStringResource)

    var isDenied: Bool {
        if case .denied = self { return true }
        return false
    }
}

struct AdministrationEmbyTunerInventoryView: View {
    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var state: AdministrationEmbyTunerLoad<[AdministrationEmbyConfiguredTuner]> = .loading
    @State private var revision = 0

    var body: some View {
        List {
            if isCurrent() {
                switch state {
                case .loading:
                    ProgressView("Loading Tuner Devices…")
                case .loaded(let tuners):
                    Section {
                        if tuners.isEmpty {
                            Text("No tuner hosts configured").foregroundStyle(.secondary)
                        }
                        ForEach(Array(tuners.enumerated()), id: \.offset) { _, tuner in
                            if tuner.isM3U {
                                NavigationLink {
                                    AdministrationEmbyM3UTunerEditor(client: client, original: tuner, isCurrent: { isCurrent() }) {
                                        revision += 1
                                    }
                                } label: {
                                    tunerRow(tuner)
                                }
                                .accessibilityIdentifier("admin.emby.livetv.tuner.m3u.edit.\(tuner.id)")
                            } else {
                                tunerRow(tuner)
                            }
                        }
                    }
                    Section {
                        NavigationLink {
                            AdministrationEmbyTunerTypesView(client: client, isCurrent: { isCurrent() }) {
                                state = .denied
                            }
                        } label: {
                            Label("Available Tuner Types", systemImage: "antenna.radiowaves.left.and.right")
                        }
                        .accessibilityIdentifier("admin.emby.livetv.tuners.types")
                    }
                case .denied:
                    Label("Administrator Access Required", systemImage: "lock")
                case .failure(let message):
                    Label(message, systemImage: "exclamationmark.triangle")
                }
            } else {
                Label("Administrator Access Required", systemImage: "lock")
            }
        }
        .navigationTitle("Tuner Devices")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(!isCurrent() || state.isDenied)
                    .accessibilityIdentifier("admin.emby.livetv.tuners.refresh")
            }
        }
        .task(id: revision) { await load() }
    }

    private func tunerRow(_ tuner: AdministrationEmbyConfiguredTuner) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                if !tuner.friendlyName.isEmpty { Text(verbatim: tuner.friendlyName) }
                else if tuner.type.lowercased() == "m3u" { Text("M3U Tuner") }
                else if tuner.type.lowercased() == "hdhomerun" { Text("HDHomeRun") }
                else if tuner.type.isEmpty { Text("Unknown") }
                else { Text(verbatim: tuner.type) }
                if !tuner.displaySource.isEmpty {
                    Text(verbatim: tuner.displaySource).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        } icon: {
            Image(systemName: "tv")
        }
    }

    private func load() async {
        guard isCurrent(), !state.isDenied else { return }
        state = .loading
        do {
            let tuners = try await client.embyTunerInventory(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), !state.isDenied else { return }
            state = .loaded(tuners)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent(), !state.isDenied else { return }
            state = administrationLiveTVAccessDenied(error) ? .denied : .failure("Could not load tuner devices")
        }
    }
}

private struct AdministrationEmbyTunerTypesView: View {
    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope
    let onAccessDenied: () -> Void

    @State private var state: AdministrationEmbyTunerLoad<[AdministrationEmbyTunerType]> = .loading
    @State private var revision = 0

    var body: some View {
        List {
            if isCurrent() {
                switch state {
                case .loading:
                    ProgressView("Loading Tuner Types…")
                case .loaded(let types):
                    if types.isEmpty {
                        Text("No tuner types advertised").foregroundStyle(.secondary)
                    }
                    ForEach(types) { type in
                        LabeledContent {
                            Text(verbatim: type.id)
                        } label: {
                            Text(verbatim: type.name)
                        }
                    }
                    if types.contains(where: { $0.id == "m3u" }) {
                        NavigationLink {
                            AdministrationEmbyM3UTunerEditor(client: client, original: nil, isCurrent: { isCurrent() }) {}
                        } label: {
                            Label("Add M3U Tuner", systemImage: "plus")
                        }
                        .accessibilityIdentifier("admin.emby.livetv.tuner.m3u.add")
                    }
                case .denied:
                    Label("Administrator Access Required", systemImage: "lock")
                case .failure(let message):
                    Label(message, systemImage: "exclamationmark.triangle")
                }
            } else {
                Label("Administrator Access Required", systemImage: "lock")
            }
        }
        .navigationTitle("Available Tuner Types")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(!isCurrent() || state.isDenied)
                    .accessibilityIdentifier("admin.emby.livetv.tuners.types.refresh")
            }
        }
        .task(id: revision) { await load() }
        .onDisappear {
            if state.isDenied { onAccessDenied() }
        }
    }

    private func load() async {
        guard isCurrent(), !state.isDenied else { return }
        state = .loading
        do {
            let types = try await client.embyAdvertisedTunerTypes(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            state = .loaded(types)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            if administrationLiveTVAccessDenied(error) {
                state = .denied
            } else {
                state = .failure("Could not load available tuner types")
            }
        }
    }
}
