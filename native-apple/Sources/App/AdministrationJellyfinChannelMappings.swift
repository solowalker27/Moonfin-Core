import Foundation
import SwiftUI

enum AdministrationJellyfinMappingError: Error {
    case unconfirmed
}

struct AdministrationJellyfinMappedChannel: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let providerChannelID: String?
    let providerChannelName: String?
    fileprivate let providerID: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name"
        case providerChannelID = "ProviderChannelId", providerChannelName = "ProviderChannelName"
        case providerID = "ProviderId"
    }

    var displayName: String { name.isEmpty ? id : name }

    fileprivate var assignedID: String? {
        guard let providerChannelID, !providerChannelID.isEmpty else { return nil }
        return providerChannelID
    }
}

struct AdministrationJellyfinProviderChannel: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    fileprivate let providerID: String?

    enum CodingKeys: String, CodingKey { case id = "Id", name = "Name", providerID = "ProviderId" }

    var displayName: String { name.isEmpty ? id : name }
}

struct AdministrationJellyfinMappingOptions: Sendable {
    let provider: AdministrationJellyfinGuideProvider
    let tunerChannels: [AdministrationJellyfinMappedChannel]
    let providerChannels: [AdministrationJellyfinProviderChannel]

    func tunerChannel(_ id: String) -> AdministrationJellyfinMappedChannel? {
        let matches = tunerChannels.filter { $0.id == id }
        return matches.count == 1 ? matches.first : nil
    }

    func providerChannel(_ id: String) -> AdministrationJellyfinProviderChannel? {
        let matches = providerChannels.filter { $0.id == id }
        return matches.count == 1 ? matches.first : nil
    }

    func replacing(_ updated: AdministrationJellyfinMappedChannel) -> Self {
        Self(provider: provider, tunerChannels: tunerChannels.map { $0.id == updated.id ? updated : $0 },
             providerChannels: providerChannels)
    }
}

extension ServerAdministrationClient {
    func jellyfinGuideChannelMappings(for selected: AdministrationJellyfinGuideProvider,
                                      isCurrent: @escaping CurrentScope = { true }) async throws
        -> AdministrationJellyfinMappingOptions {
        guard providerKind == .jellyfin, selected.isXMLTV else { throw AdministrationConfigurationError.unsupported }
        guard selected.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let inventory = try await jellyfinGuideDataInventory(isCurrent: isCurrent)
        let matching = inventory.providers.filter { $0.id == selected.id }
        guard matching.count == 1, let current = matching.first, selected.matchesGuideSource(current) else {
            throw AdministrationConfigurationError.changed
        }
        struct Response: Decodable {
            let tunerChannels: [AdministrationJellyfinMappedChannel]
            let providerChannels: [AdministrationJellyfinProviderChannel]

            enum CodingKeys: String, CodingKey {
                case tunerChannels = "TunerChannels", providerChannels = "ProviderChannels"
            }
        }
        let data = try await administrationRequest(path: ["LiveTv", "ChannelMappingOptions"],
            query: [URLQueryItem(name: "providerId", value: current.id)], isCurrent: isCurrent, cacheControl: "no-store")
        let result = try JSONDecoder().decode(Response.self, from: data)
        let guide = result.providerChannels.filter {
            !$0.id.isEmpty && ($0.providerID == nil || $0.providerID == current.id)
        }.sorted {
            let comparison = $0.displayName.localizedStandardCompare($1.displayName)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
        let tuners = result.tunerChannels.filter {
            !$0.id.isEmpty && ($0.providerID == nil || $0.providerID == current.id)
        }
        return AdministrationJellyfinMappingOptions(provider: current, tunerChannels: tuners, providerChannels: guide)
    }

    func setJellyfinGuideChannelMapping(in snapshot: AdministrationJellyfinMappingOptions, tunerChannelID: String,
                                       providerChannelID: String, isCurrent: @escaping CurrentScope = { true }) async throws
        -> AdministrationJellyfinMappedChannel {
        guard providerKind == .jellyfin, snapshot.provider.isXMLTV else { throw AdministrationConfigurationError.unsupported }
        guard snapshot.provider.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        guard let original = snapshot.tunerChannel(tunerChannelID),
              let selected = snapshot.providerChannel(providerChannelID) else { throw AdministrationConfigurationError.changed }
        if original.assignedID == selected.id { return original }

        let fresh = try await jellyfinGuideChannelMappings(for: snapshot.provider, isCurrent: isCurrent)
        guard let tuner = fresh.tunerChannel(original.id), tuner.name == original.name, tuner.assignedID == original.assignedID,
              let guide = fresh.providerChannel(selected.id), guide.name == selected.name else {
            throw AdministrationConfigurationError.changed
        }

        let body = try JSONEncoder().encode([
            "ProviderId": fresh.provider.id,
            "TunerChannelId": tuner.id,
            "ProviderChannelId": guide.id,
        ])
        do {
            let data = try await administrationRequest(path: ["LiveTv", "ChannelMappings"], method: "POST", body: body,
                                                       contentType: "application/json", isCurrent: isCurrent, cacheControl: "no-store")
            let acknowledgement = try JSONDecoder().decode(AdministrationJellyfinMappedChannel.self, from: data)
            guard acknowledgement.id == tuner.id, acknowledgement.assignedID == guide.id,
                  acknowledgement.providerID == nil || acknowledgement.providerID == fresh.provider.id else {
                throw AdministrationJellyfinMappingError.unconfirmed
            }
            return acknowledgement
        } catch {
            if error is CancellationError { throw error }
            if case MediaServerError.http(let status) = error, (400..<500).contains(status), status != 408 { throw error }
            throw AdministrationJellyfinMappingError.unconfirmed
        }
    }
}

struct AdministrationJellyfinChannelMappingsView: View {
    let client: ServerAdministrationClient
    let provider: AdministrationJellyfinGuideProvider
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var options: AdministrationJellyfinMappingOptions?
    @State private var editing: AdministrationJellyfinMappedChannel?
    @State private var saving: Task<Void, Never>?
    @State private var failure: LocalizedStringResource?
    @State private var needsRefresh = false
    @State private var revision = 0

    var body: some View {
        List {
            if !isCurrent() {
                notice("Administrator Access Required")
            } else {
                if let failure { notice(failure) }
                if let options {
                    if !provider.displaySource.isEmpty {
                        Text(verbatim: provider.displaySource).foregroundStyle(.secondary)
                    }
                    if options.tunerChannels.isEmpty {
                        Text("No tuner channels available").foregroundStyle(.secondary)
                    }
                    ForEach(Array(options.tunerChannels.enumerated()), id: \.offset) { _, channel in
                        Button {
                            editing = channel
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: channel.displayName)
                                if let title = mappedName(channel, in: options) {
                                    Text(verbatim: title).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityLabel(Text(verbatim: channel.displayName))
                        .accessibilityValue(mappedName(channel, in: options).map { Text(verbatim: $0) } ?? Text("No guide channel assigned"))
                        .accessibilityIdentifier("admin.livetv.mapping.tuner.\(channel.id)")
                        .disabled(saving != nil || needsRefresh || options.tunerChannel(channel.id) == nil)
                    }
                } else if failure == nil {
                    ProgressView("Loading Channel Mapping…")
                }
            }
        }
        .navigationTitle("Map Channels")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(!isCurrent() || saving != nil)
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { saving?.cancel() }
        .sheet(item: $editing) { tuner in
            if let options {
                AdministrationJellyfinMappingPicker(tuner: tuner, options: options, saving: saving != nil,
                    isCurrent: isCurrent) { selectedID in
                    save(tuner: tuner, guideID: selectedID, options: options)
                }
            }
        }
    }

    private func mappedName(_ channel: AdministrationJellyfinMappedChannel, in options: AdministrationJellyfinMappingOptions) -> String? {
        if let name = channel.providerChannelName, !name.isEmpty { return name }
        guard let assigned = channel.assignedID else { return nil }
        return options.providerChannel(assigned)?.displayName ?? assigned
    }

    private func notice(_ title: LocalizedStringResource) -> some View {
        Label { Text(title) } icon: { Image(systemName: "exclamationmark.circle") }
    }

    private func load() async {
        guard isCurrent(), saving == nil else { return }
        options = nil
        failure = nil
        do {
            let loaded = try await client.jellyfinGuideChannelMappings(for: provider, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            options = loaded
            needsRefresh = false
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            if administrationLiveTVAccessDenied(error) {
                failure = "Administrator Access Required"
            } else if case AdministrationConfigurationError.changed = error {
                failure = "Guide provider changed on the server"
            } else {
                failure = "Could not load channel mapping"
            }
        }
    }

    private func save(tuner: AdministrationJellyfinMappedChannel, guideID: String, options: AdministrationJellyfinMappingOptions) {
        guard isCurrent(), !needsRefresh, saving == nil else { return }
        failure = nil
        saving = Task {
            defer { saving = nil }
            do {
                let updated = try await client.setJellyfinGuideChannelMapping(in: options, tunerChannelID: tuner.id,
                                                                            providerChannelID: guideID, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                self.options = options.replacing(updated)
                editing = nil
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                editing = nil
                if administrationLiveTVAccessDenied(error) {
                    self.options = nil
                    failure = "Administrator Access Required"
                } else if case AdministrationConfigurationError.changed = error {
                    needsRefresh = true
                    failure = "Channel mapping changed on the server. Refresh to review current channels."
                } else if error is AdministrationJellyfinMappingError {
                    needsRefresh = true
                    failure = "The server did not confirm the mapping. Refresh to review current channels."
                } else {
                    failure = "Could not save channel mapping"
                }
            }
        }
    }
}

private struct AdministrationJellyfinMappingPicker: View {
    let tuner: AdministrationJellyfinMappedChannel
    let options: AdministrationJellyfinMappingOptions
    let saving: Bool
    let isCurrent: ServerAdministrationClient.CurrentScope
    let save: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: String?
    @State private var query = ""

    init(tuner: AdministrationJellyfinMappedChannel, options: AdministrationJellyfinMappingOptions, saving: Bool,
         isCurrent: @escaping ServerAdministrationClient.CurrentScope, save: @escaping (String) -> Void) {
        self.tuner = tuner
        self.options = options
        self.saving = saving
        self.isCurrent = isCurrent
        self.save = save
        _selectedID = State(initialValue: tuner.assignedID)
    }

    private var visibleChannels: [AdministrationJellyfinProviderChannel] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return options.providerChannels }
        return options.providerChannels.filter { $0.displayName.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !isCurrent() {
                    Label("Administrator Access Required", systemImage: "lock")
                } else {
                    if options.providerChannels.isEmpty { Text("No guide channels available") }
                    ForEach(Array(visibleChannels.enumerated()), id: \.offset) { _, channel in
                        Button {
                            selectedID = channel.id
                        } label: {
                            HStack {
                                Text(verbatim: channel.displayName)
                                Spacer()
                                if selectedID == channel.id { Image(systemName: "checkmark").accessibilityHidden(true) }
                            }
                        }
                        .accessibilityAddTraits(selectedID == channel.id ? .isSelected : [])
                        .accessibilityIdentifier("admin.livetv.mapping.option.\(channel.id)")
                        .disabled(options.providerChannel(channel.id) == nil || saving)
                    }
                }
            }
            .searchable(text: $query, prompt: "Find guide channels")
            .navigationTitle(tuner.displayName)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                        .accessibilityIdentifier("admin.livetv.mapping.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { if let selectedID { save(selectedID) } }
                        .disabled(!isCurrent() || saving || selectedID == nil || selectedID == tuner.assignedID)
                        .accessibilityIdentifier("admin.livetv.mapping.save")
                }
            }
        }
        #if os(iOS)
        .interactiveDismissDisabled(saving)
        #endif
    }
}
