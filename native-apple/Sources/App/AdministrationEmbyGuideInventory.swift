import CryptoKit
import SwiftUI

enum AdministrationEmbyGuideType: String, Hashable, Identifiable, Sendable {
    case embyGuideData = "embygn"
    case xmltv

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .embyGuideData: LocalizedStringResource("Emby Guide Data")
        case .xmltv: LocalizedStringResource("XMLTV")
        }
    }
}

struct AdministrationEmbyGuideProvider: Sendable {
    let id: String
    let type: String
    let displaySource: String
    let accountID: String
    let isXMLTV: Bool
    let hasStoredXMLTVPath: Bool
    private let sourceIdentity: SHA256.Digest

    init?(row: [String: Any], accountID: String) {
        guard let id = row["Id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.id = id
        self.accountID = accountID
        let serverType = row["Type"] as? String ?? ""
        type = serverType.trimmingCharacters(in: .whitespacesAndNewlines)
        isXMLTV = serverType == AdministrationEmbyGuideType.xmltv.rawValue
        let rawPath = row["Path"] as? String ?? ""
        sourceIdentity = SHA256.hash(data: Data(rawPath.utf8))
        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = path.isEmpty ? (row["ListingsId"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : path
        if source.rangeOfCharacter(from: .controlCharacters) != nil
            || (source.contains("://") && URLComponents(string: source)?.host == nil) {
            displaySource = ""
        } else {
            displaySource = administrationLiveTVDisplayLocation(source)
        }
        hasStoredXMLTVPath = isXMLTV && !path.isEmpty && !displaySource.isEmpty
    }

    func matchesXMLTVSource(_ other: Self) -> Bool {
        isXMLTV && other.isXMLTV && accountID == other.accountID && id.utf8.elementsEqual(other.id.utf8)
            && sourceIdentity == other.sourceIdentity
    }
}

struct AdministrationEmbyGuideInventory: Sendable {
    let configured: [AdministrationEmbyGuideProvider]
    let advertised: [AdministrationEmbyGuideType]
}

extension ServerAdministrationClient {
    func embyGuideInventory(isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEmbyGuideInventory {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        let configured = try await embyGuideProviderRows(isCurrent: isCurrent).compactMap {
            AdministrationEmbyGuideProvider(row: $0, accountID: currentAccountID)
        }
        let advertised = try await embyAdvertisedGuideTypes(isCurrent: isCurrent)
        return AdministrationEmbyGuideInventory(configured: configured, advertised: advertised)
    }

    func embyGuideProviderRows(requiringCompleteInventory: Bool = false, isCurrent: @escaping CurrentScope) async throws -> [[String: Any]] {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        let document = try await readAdministrationConfiguration(["System", "Configuration", "livetv"],
                                                                   isCurrent: isCurrent, cacheControl: "no-store")
        guard let values = document["ListingProviders"], !(values is NSNull) else {
            if requiringCompleteInventory { throw MediaServerError.invalidResponse }
            return []
        }
        guard let entries = values as? [Any] else { throw MediaServerError.invalidResponse }
        let rows = entries.compactMap { $0 as? [String: Any] }
        if requiringCompleteInventory {
            let identified = rows.count == entries.count && rows.allSatisfy { row in
                guard let id = row["Id"] as? String, let type = row["Type"] as? String else { return false }
                return !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !type.isEmpty
            }
            guard identified else { throw MediaServerError.invalidResponse }
        }
        return rows
    }

    func embyAdvertisedGuideTypes(isCurrent: @escaping CurrentScope) async throws -> [AdministrationEmbyGuideType] {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        let data = try await administrationRequest(path: ["LiveTv", "ListingProviders", "Available"],
                                                    isCurrent: isCurrent, cacheControl: "no-store")
        guard let entries = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw MediaServerError.invalidResponse
        }
        var seen: Set<AdministrationEmbyGuideType> = []
        return entries.compactMap { entry in
            guard let id = (entry as? [String: Any])?["Id"] as? String,
                  let type = AdministrationEmbyGuideType(rawValue: id), seen.insert(type).inserted else { return nil }
            return type
        }
    }
}

struct AdministrationEmbyGuideInventoryView: View {
    private enum LoadState {
        case loading
        case loaded(AdministrationEmbyGuideInventory)
        case denied
        case failed
    }

    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var state: LoadState = .loading
    @State private var revision = 0
    @State private var removalCandidate: AdministrationEmbyGuideProvider?
    @State private var confirmingRemoval = false
    @State private var removal: Task<Void, Never>?
    @State private var removalFailure: LocalizedStringResource?

    var body: some View {
        List {
            if !isCurrent() {
                accessDenied
            } else {
                switch state {
                case .loading:
                    ProgressView("Loading Guide Data Providers…")
                case .loaded(let inventory):
                    if let removalFailure {
                        Section { Label(removalFailure, systemImage: "exclamationmark.triangle") }
                    }
                    if removal != nil { ProgressView("Removing guide provider…") }
                    configuredProviders(inventory.configured, canEditXMLTV: inventory.advertised.contains(.xmltv))
                    advertisedTypes(inventory.advertised)
                    AdministrationGuideRefreshView(client: client, isCurrent: isCurrent)
                case .denied:
                    accessDenied
                case .failed:
                    Label("Could not load guide data providers", systemImage: "exclamationmark.triangle")
                }
            }
        }
        .disabled(removal != nil)
        .navigationTitle("Guide Data Providers")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(!isCurrent() || removal != nil)
                    .accessibilityIdentifier("admin.emby.livetv.guide.refresh")
            }
        }
        .alert("Delete guide provider", isPresented: $confirmingRemoval, presenting: removalCandidate) { provider in
            Button("Cancel", role: .cancel) { removalCandidate = nil }
            Button("Delete", role: .destructive) { remove(provider) }
        } message: { provider in
            let name = "XMLTV"
            if provider.displaySource.isEmpty {
                Text("Delete \(name) from this server?")
            } else {
                Text("Delete \(name) from this server?\n\(provider.displaySource)")
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { removal?.cancel() }
    }

    private var accessDenied: some View {
        Label("Administrator Access Required", systemImage: "lock")
    }

    private func configuredProviders(_ providers: [AdministrationEmbyGuideProvider], canEditXMLTV: Bool) -> some View {
        Section("Configured Providers") {
            if providers.isEmpty {
                Text("No listing providers configured").foregroundStyle(.secondary)
            }
            ForEach(Array(providers.enumerated()), id: \.offset) { _, provider in
                let unique = providers.filter { $0.id.caseInsensitiveCompare(provider.id) == .orderedSame }.count == 1
                let eligible = provider.isXMLTV && unique && removalFailure == nil
                let canRemove = eligible && provider.hasStoredXMLTVPath
                Group {
                    if canEditXMLTV && eligible {
                        NavigationLink { [isCurrent] in
                            AdministrationEmbyXMLTVGuideEditor(
                                client: client, original: provider, isCurrent: { @MainActor @Sendable in isCurrent() }
                            ) {
                                revision += 1
                            }
                        } label: {
                            providerLabel(provider)
                        }
                        .accessibilityIdentifier("admin.emby.livetv.guide.xmltv.edit.\(provider.id)")
                    } else {
                        providerLabel(provider)
                    }
                }
                #if os(iOS)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if canRemove { removalAction(provider).tint(.red) }
                }
                #else
                .contextMenu {
                    if canRemove { removalAction(provider, role: .destructive) }
                }
                #endif
            }
        }
    }

    private func removalAction(_ provider: AdministrationEmbyGuideProvider, role: ButtonRole? = nil) -> some View {
        Button(role: role) {
            guard isCurrent(), removal == nil, removalFailure == nil else { return }
            removalCandidate = provider
            confirmingRemoval = true
        } label: {
            Label("Delete guide provider", systemImage: "trash")
        }
        .accessibilityIdentifier("admin.emby.livetv.guide.xmltv.delete.\(provider.id)")
    }

    private func remove(_ provider: AdministrationEmbyGuideProvider) {
        removalCandidate = nil
        guard isCurrent(), removal == nil, removalFailure == nil, case .loaded(let inventory) = state,
              inventory.configured.contains(where: { $0.matchesXMLTVSource(provider) }) else { return }
        removal = Task {
            defer { removal = nil }
            do {
                let remaining = try await client.removeEmbyXMLTVGuide(provider, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                state = .loaded(AdministrationEmbyGuideInventory(configured: remaining, advertised: inventory.advertised))
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    state = .denied
                } else if case AdministrationConfigurationError.changed = error {
                    removalFailure = "Guide provider changed on the server"
                } else if case AdministrationJellyfinGuideError.removalUnconfirmed = error {
                    removalFailure = AdministrationJellyfinGuideError.removalUnconfirmed.description
                } else {
                    removalFailure = "Could not remove guide provider"
                }
            }
        }
    }


    private func providerLabel(_ provider: AdministrationEmbyGuideProvider) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                if let type = AdministrationEmbyGuideType(rawValue: provider.type.lowercased()) {
                    Text(type.title)
                } else if provider.type.isEmpty {
                    Text("Unknown")
                } else {
                    Text(verbatim: provider.type)
                }
                if !provider.displaySource.isEmpty {
                    Text(verbatim: provider.displaySource)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } icon: {
            Image(systemName: "calendar")
        }
    }

    private func advertisedTypes(_ types: [AdministrationEmbyGuideType]) -> some View {
        Section("Available Guide Types") {
            if types.isEmpty {
                Text("No guide provider types advertised").foregroundStyle(.secondary)
            }
            ForEach(types) { type in
                Text(type.title)
                    .accessibilityIdentifier("admin.emby.livetv.guide.type.\(type.id)")
            }
            if types.contains(.xmltv) {
                NavigationLink { [isCurrent] in
                    AdministrationEmbyXMLTVGuideEditor(
                        client: client, original: nil, isCurrent: { @MainActor @Sendable in isCurrent() }
                    ) {
                        revision += 1
                    }
                } label: {
                    Label("Add XMLTV provider", systemImage: "plus")
                }
                .disabled(removalFailure != nil)
                .accessibilityIdentifier("admin.emby.livetv.guide.xmltv.add")
            }
        }
    }

    private func load() async {
        guard isCurrent(), removal == nil else { return }
        state = .loading
        do {
            let inventory = try await client.embyGuideInventory(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), removal == nil else { return }
            removalFailure = nil
            state = .loaded(inventory)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            state = administrationLiveTVAccessDenied(error) ? .denied : .failed
        }
    }
}
