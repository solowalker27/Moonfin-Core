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

    fileprivate init?(row: [String: Any]) {
        guard let id = row["Id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.id = id
        type = (row["Type"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let path = (row["Path"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let source = path.isEmpty ? (row["ListingsId"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : path
        if source.rangeOfCharacter(from: .controlCharacters) != nil
            || (source.contains("://") && URLComponents(string: source)?.host == nil) {
            displaySource = ""
        } else {
            displaySource = administrationLiveTVDisplayLocation(source)
        }
    }
}

struct AdministrationEmbyGuideInventory: Sendable {
    let configured: [AdministrationEmbyGuideProvider]
    let advertised: [AdministrationEmbyGuideType]
}

extension ServerAdministrationClient {
    func embyGuideInventory(isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEmbyGuideInventory {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        let document = try await readAdministrationConfiguration(["System", "Configuration", "livetv"],
                                                                   isCurrent: isCurrent, cacheControl: "no-store")
        let configured: [AdministrationEmbyGuideProvider]
        if let values = document["ListingProviders"], !(values is NSNull) {
            guard let entries = values as? [Any] else { throw MediaServerError.invalidResponse }
            configured = entries.compactMap { entry in
                (entry as? [String: Any]).flatMap(AdministrationEmbyGuideProvider.init(row:))
            }
        } else {
            configured = []
        }

        let data = try await administrationRequest(path: ["LiveTv", "ListingProviders", "Available"],
                                                    isCurrent: isCurrent, cacheControl: "no-store")
        guard let entries = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw MediaServerError.invalidResponse
        }
        var seen: Set<AdministrationEmbyGuideType> = []
        let advertised: [AdministrationEmbyGuideType] = entries.compactMap { entry in
            guard let id = (entry as? [String: Any])?["Id"] as? String,
                  let type = AdministrationEmbyGuideType(rawValue: id), seen.insert(type).inserted else { return nil }
            return type
        }
        return AdministrationEmbyGuideInventory(configured: configured, advertised: advertised)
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

    var body: some View {
        List {
            if !isCurrent() {
                accessDenied
            } else {
                switch state {
                case .loading:
                    ProgressView("Loading Guide Data Providers…")
                case .loaded(let inventory):
                    configuredProviders(inventory.configured)
                    advertisedTypes(inventory.advertised)
                case .denied:
                    accessDenied
                case .failed:
                    Label("Could not load guide data providers", systemImage: "exclamationmark.triangle")
                }
            }
        }
        .navigationTitle("Guide Data Providers")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(!isCurrent())
                    .accessibilityIdentifier("admin.emby.livetv.guide.refresh")
            }
        }
        .task(id: revision) { await load() }
    }

    private var accessDenied: some View {
        Label("Administrator Access Required", systemImage: "lock")
    }

    private func configuredProviders(_ providers: [AdministrationEmbyGuideProvider]) -> some View {
        Section("Configured Providers") {
            if providers.isEmpty {
                Text("No listing providers configured").foregroundStyle(.secondary)
            }
            ForEach(Array(providers.enumerated()), id: \.offset) { _, provider in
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
        }
    }

    private func load() async {
        guard isCurrent() else { return }
        state = .loading
        do {
            let inventory = try await client.embyGuideInventory(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            state = .loaded(inventory)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            state = administrationLiveTVAccessDenied(error) ? .denied : .failed
        }
    }
}
