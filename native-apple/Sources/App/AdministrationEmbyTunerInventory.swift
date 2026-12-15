import CryptoKit
import SwiftUI

struct AdministrationEmbyConfiguredTuner: Sendable {
    let id: String
    let type: String
    let friendlyName: String
    let displaySource: String
    let accountID: String
    private let sourceIdentity: SHA256.Digest
    private let deviceID: String?

    var removalKind: AdministrationEmbyTunerKind? {
        switch AdministrationEmbyTunerKind(rawValue: type) {
        case .m3u: .m3u
        case .hdHomeRun where deviceID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false: .hdHomeRun
        default: nil
        }
    }

    init?(values: [String: Any], accountID: String) {
        guard let id = values["Id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.id = id
        self.accountID = accountID
        type = values["Type"] as? String ?? ""
        friendlyName = (values["FriendlyName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let source = values["Url"] as? String ?? ""
        displaySource = administrationLiveTVDisplayLocation(source.trimmingCharacters(in: .whitespacesAndNewlines))
        sourceIdentity = SHA256.hash(data: Data(source.utf8))
        deviceID = values["DeviceId"] as? String
    }

    func matchesTarget(_ other: Self) -> Bool {
        id.utf8.elementsEqual(other.id.utf8) && type == other.type && accountID == other.accountID
            && sourceIdentity == other.sourceIdentity && deviceID == other.deviceID && friendlyName == other.friendlyName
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

    func embyTunerDocuments(requiringCompleteInventory: Bool = false,
                            isCurrent: @escaping CurrentScope) async throws -> [[String: Any]] {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        let data = try await administrationRequest(path: ["System", "Configuration", "livetv"], isCurrent: isCurrent,
                                                   cacheControl: "no-store")
        guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        guard let hosts = document["TunerHosts"], !(hosts is NSNull) else {
            if requiringCompleteInventory { throw MediaServerError.invalidResponse }
            return []
        }
        guard let entries = hosts as? [Any] else { throw MediaServerError.invalidResponse }
        let rows = entries.compactMap { $0 as? [String: Any] }
        if requiringCompleteInventory {
            guard rows.count == entries.count, rows.allSatisfy({ row in
                guard let id = row["Id"] as? String, let type = row["Type"] as? String else { return false }
                return !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !type.isEmpty
            }) else { throw MediaServerError.invalidResponse }
        }
        return rows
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
    @State private var removalCandidate: AdministrationEmbyConfiguredTuner?
    @State private var confirmingRemoval = false
    @State private var removal: Task<Void, Never>?
    @State private var removalFailure: LocalizedStringResource?
    @State private var discoveries: [AdministrationEmbyDiscoveredTuner]?
    @State private var discovery: Task<Void, Never>?
    @State private var discoveryFailure: LocalizedStringResource?

    var body: some View {
        List {
            if isCurrent() {
                switch state {
                case .loading:
                    ProgressView("Loading Tuner Devices…")
                case .loaded(let tuners):
                    if let removalFailure {
                        Section { Label(removalFailure, systemImage: "exclamationmark.triangle") }
                    }
                    if removal != nil { ProgressView("Removing tuner device…") }
                    Section {
                        if tuners.isEmpty {
                            Text("No tuner hosts configured").foregroundStyle(.secondary)
                        }
                        ForEach(Array(tuners.enumerated()), id: \.offset) { _, tuner in
                            inventoryRow(tuner, among: tuners)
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
                    discoverySection
                case .denied:
                    Label("Administrator Access Required", systemImage: "lock")
                case .failure(let message):
                    Label(message, systemImage: "exclamationmark.triangle")
                }
            } else {
                Label("Administrator Access Required", systemImage: "lock")
            }
        }
        .disabled(removal != nil)
        .navigationTitle("Tuner Devices")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    discoveries = nil
                    discoveryFailure = nil
                    revision += 1
                }
                .disabled(!isCurrent() || state.isDenied || removal != nil || discovery != nil)
                    .accessibilityIdentifier("admin.emby.livetv.tuners.refresh")
            }
        }
        .alert("Delete tuner device", isPresented: $confirmingRemoval, presenting: removalCandidate) { tuner in
            Button("Cancel", role: .cancel) { removalCandidate = nil }
            Button("Delete", role: .destructive) { remove(tuner) }
        } message: { tuner in
            let kindName = tuner.removalKind == .hdHomeRun ? String(localized: "HDHomeRun") : String(localized: "M3U Tuner")
            let name = tuner.friendlyName.isEmpty ? kindName : tuner.friendlyName
            if tuner.displaySource.isEmpty {
                Text("Delete \(name) from this server?")
            } else {
                Text("Delete \(name) from this server?\n\(tuner.displaySource)")
            }
        }
        .task(id: revision) { await load() }
        .onDisappear {
            removal?.cancel()
            discovery?.cancel()
        }
    }

    private var discoverySection: some View {
        Section {
            Button("Detect my devices", systemImage: "dot.radiowaves.left.and.right", action: discover)
                .disabled(discovery != nil || removalFailure != nil)
                .accessibilityIdentifier("admin.emby.livetv.tuners.discover")
            if discovery != nil {
                ProgressView("Discovering tuner devices…")
            } else if let discoveryFailure {
                Label(discoveryFailure, systemImage: "exclamationmark.triangle")
            } else if discoveries?.isEmpty == true {
                Text("No new devices found").foregroundStyle(.secondary)
            }
            ForEach(discoveries ?? []) { device in
                NavigationLink {
                    AdministrationEmbyTunerEditor(client: client, kind: .hdHomeRun, original: nil,
                                                  discovered: device, isCurrent: { isCurrent() }) {
                        discoveries?.removeAll { $0.id == device.id }
                        revision += 1
                    }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: device.name.isEmpty ? device.address : device.name)
                            if !device.name.isEmpty {
                                Text(verbatim: device.address).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                    }
                }
                .disabled(removalFailure != nil)
                .accessibilityHint("Opens the tuner to review before adding.")
                .accessibilityIdentifier("admin.emby.livetv.tuner.hdhomerun.discovered.\(device.id)")
            }
        }
    }

    private func discover() {
        guard isCurrent(), discovery == nil, removal == nil, removalFailure == nil else { return }
        discoveries = nil
        discoveryFailure = nil
        discovery = Task {
            defer { discovery = nil }
            do {
                let results = try await client.embyDiscoverHDHomeRunTuners(isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent(), !state.isDenied else { return }
                discoveries = results
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    state = .denied
                } else {
                    discoveryFailure = (error as? AdministrationEmbyTunerError)?.description ?? "Could not discover tuner devices"
                }
            }
        }
    }

    private func inventoryRow(_ tuner: AdministrationEmbyConfiguredTuner,
                              among tuners: [AdministrationEmbyConfiguredTuner]) -> some View {
        let unique = tuners.filter { $0.id.caseInsensitiveCompare(tuner.id) == .orderedSame }.count == 1
        let removalKind = removalFailure == nil && unique ? tuner.removalKind : nil
        return Group {
            if let kind = AdministrationEmbyTunerKind(rawValue: tuner.type), removalFailure == nil {
                NavigationLink {
                    AdministrationEmbyTunerEditor(client: client, kind: kind, original: tuner,
                                                  isCurrent: { isCurrent() }) {
                        revision += 1
                    }
                } label: {
                    tunerRow(tuner)
                }
                .accessibilityIdentifier("\(kind.accessibilityPrefix).edit.\(tuner.id)")
            } else {
                tunerRow(tuner)
            }
        }
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if let removalKind { removalAction(tuner, kind: removalKind).tint(.red) }
        }
        #else
        .contextMenu {
            if let removalKind { removalAction(tuner, kind: removalKind, role: .destructive) }
        }
        #endif
    }

    private func removalAction(_ tuner: AdministrationEmbyConfiguredTuner, kind: AdministrationEmbyTunerKind,
                               role: ButtonRole? = nil) -> some View {
        Button(role: role) {
            guard isCurrent(), removal == nil, removalFailure == nil else { return }
            removalCandidate = tuner
            confirmingRemoval = true
        } label: {
            Label("Delete tuner device", systemImage: "trash")
        }
        .accessibilityIdentifier("\(kind.accessibilityPrefix).delete.\(tuner.id)")
    }

    private func remove(_ tuner: AdministrationEmbyConfiguredTuner) {
        removalCandidate = nil
        guard let kind = tuner.removalKind, isCurrent(), removal == nil, removalFailure == nil else { return }
        removal = Task {
            defer { removal = nil }
            do {
                let remaining = try await client.removeEmbyTuner(tuner, kind: kind, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                state = .loaded(remaining)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    state = .denied
                } else if case AdministrationConfigurationError.changed = error {
                    removalFailure = "Tuner changed on the server"
                } else if case AdministrationEmbyTunerError.removalUnconfirmed = error {
                    removalFailure = AdministrationEmbyTunerError.removalUnconfirmed.description
                } else {
                    removalFailure = "Could not remove tuner device"
                }
            }
        }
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
        guard isCurrent(), !state.isDenied, removal == nil else { return }
        state = .loading
        do {
            let tuners = try await client.embyTunerInventory(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), !state.isDenied, removal == nil else { return }
            removalFailure = nil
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
                    ForEach(AdministrationEmbyTunerKind.allCases, id: \.self) { kind in
                        if types.contains(where: { $0.id == kind.rawValue }) {
                            NavigationLink {
                                AdministrationEmbyTunerEditor(client: client, kind: kind, original: nil,
                                                              isCurrent: { isCurrent() }) {}
                            } label: {
                                Label { Text(kind.addTitle) } icon: { Image(systemName: "plus") }
                            }
                            .accessibilityIdentifier("\(kind.accessibilityPrefix).add")
                        }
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
