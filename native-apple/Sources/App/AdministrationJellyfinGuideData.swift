import Foundation
import SwiftUI

enum AdministrationJellyfinGuideError: Error {
    case sourceRequired, invalidText, unconfirmed, removalUnconfirmed

    var description: LocalizedStringResource {
        switch self {
        case .sourceRequired: "Enter an XMLTV file or URL."
        case .invalidText: "Enter each text value on one line."
        case .unconfirmed: "The server did not confirm the guide provider save. Refresh the list before trying again."
        case .removalUnconfirmed: "The server did not confirm the guide provider removal. Refresh the list before trying again."
        }
    }
}

enum AdministrationXMLTVField: String, CaseIterable {
    case path = "Path"
    case moviePrefix = "MoviePrefix"
    case movieCategories = "MovieCategories"
    case kidsCategories = "KidsCategories"
    case newsCategories = "NewsCategories"
    case sportsCategories = "SportsCategories"
    case userAgent = "UserAgent"
    case enableAllTuners = "EnableAllTuners"
    case enabledTuners = "EnabledTuners"
}

struct AdministrationXMLTVGuideDraft: Equatable, Sendable {
    var path = ""
    var moviePrefix = ""
    var movieCategories = ""
    var kidsCategories = ""
    var newsCategories = ""
    var sportsCategories = ""
    var userAgent = ""
    var enableAllTuners = true
    var enabledTuners: Set<String> = []

    init() {}

    init(values: [String: Any], tunerIDs: [String]) {
        func text(_ field: AdministrationXMLTVField) -> String { values[field.rawValue] as? String ?? "" }
        func categories(_ field: AdministrationXMLTVField) -> String {
            (values[field.rawValue] as? [String] ?? []).joined(separator: "|")
        }

        path = text(.path)
        moviePrefix = text(.moviePrefix)
        movieCategories = categories(.movieCategories)
        kidsCategories = categories(.kidsCategories)
        newsCategories = categories(.newsCategories)
        sportsCategories = categories(.sportsCategories)
        userAgent = text(.userAgent)
        let allTuners = values[AdministrationXMLTVField.enableAllTuners.rawValue] as? Bool ?? true
        enableAllTuners = allTuners
        let configured = Set(values[AdministrationXMLTVField.enabledTuners.rawValue] as? [String] ?? [])
        enabledTuners = Set(tunerIDs.filter { allTuners || configured.contains($0) })
    }

    fileprivate func changesTunerPolicy(from original: Self?) -> Bool {
        original?.enableAllTuners != enableAllTuners || (!enableAllTuners && original?.enabledTuners != enabledTuners)
    }

    func edits(from original: Self?, assignedTuners: [String]) throws
        -> [AdministrationXMLTVField: AdministrationConfigurationEdit] {
        let location = try singleLine(path)
        guard !location.isEmpty else { throw AdministrationJellyfinGuideError.sourceRequired }
        var edits: [AdministrationXMLTVField: AdministrationConfigurationEdit] = [:]
        if original?.path != path { edits[.path] = .string(location) }

        let optionalText: [(AdministrationXMLTVField, KeyPath<Self, String>)] = [
            (.moviePrefix, \.moviePrefix), (.userAgent, \.userAgent),
        ]
        for (field, keyPath) in optionalText where original?[keyPath: keyPath] != self[keyPath: keyPath] {
            let value = try singleLine(self[keyPath: keyPath])
            edits[field] = value.isEmpty ? .null : .string(value)
        }

        let categoryText: [(AdministrationXMLTVField, KeyPath<Self, String>)] = [
            (.movieCategories, \.movieCategories), (.kidsCategories, \.kidsCategories),
            (.newsCategories, \.newsCategories), (.sportsCategories, \.sportsCategories),
        ]
        for (field, keyPath) in categoryText where original?[keyPath: keyPath] != self[keyPath: keyPath] {
            let value = try singleLine(self[keyPath: keyPath])
            let categories = value.split(separator: "|")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            edits[field] = .strings(categories)
        }

        if changesTunerPolicy(from: original) {
            edits[.enableAllTuners] = .bool(enableAllTuners)
            edits[.enabledTuners] = .strings(assignedTuners)
        }
        return edits
    }

    private func singleLine(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.rangeOfCharacter(from: .controlCharacters) == nil else { throw AdministrationJellyfinGuideError.invalidText }
        return trimmed
    }
}

struct AdministrationJellyfinGuideProvider: Identifiable, Sendable {
    let id: String
    let type: String
    let displaySource: String
    let accountID: String
    private let path: String
    fileprivate let xmltvArchive: Data?
    fileprivate let schedulesDirectSettings: AdministrationSchedulesDirectSettings?

    var isXMLTV: Bool { type.lowercased() == "xmltv" }
    var isSchedulesDirect: Bool { type.lowercased() == "schedulesdirect" }

    func matchesGuideSource(_ other: Self) -> Bool {
        id == other.id && type == other.type && accountID == other.accountID && path == other.path
    }

    fileprivate init?(values: [String: Any], accountID: String) throws {
        guard let id = values["Id"] as? String, !id.isEmpty else { return nil }
        let type = values["Type"] as? String ?? ""
        self.id = id
        self.type = type
        self.accountID = accountID
        xmltvArchive = type.lowercased() == "xmltv" ? try JSONSerialization.data(withJSONObject: values) : nil
        schedulesDirectSettings = type.lowercased() == "schedulesdirect"
            ? AdministrationSchedulesDirectSettings(values: values) : nil
        path = values["Path"] as? String ?? ""
        displaySource = administrationLiveTVDisplayLocation(path.isEmpty ? values["ListingsId"] as? String ?? "" : path)
    }
}

struct AdministrationXMLTVGuideSeed: Sendable {
    let draft: AdministrationXMLTVGuideDraft
    let tuners: [AdministrationJellyfinTuner]
    fileprivate let original: AdministrationJellyfinGuideProvider?
    fileprivate let archive: Data
    fileprivate let baseline: [AdministrationXMLTVField: Data]
    fileprivate let accountID: String

    fileprivate init(values: [String: Any], accountID: String, tuners: [AdministrationJellyfinTuner],
                     original: AdministrationJellyfinGuideProvider?) throws {
        self.original = original
        self.accountID = accountID
        self.tuners = tuners
        archive = try JSONSerialization.data(withJSONObject: values)
        baseline = try AdministrationConfigurationDocument.fragments(AdministrationXMLTVField.allCases, in: values)
        draft = AdministrationXMLTVGuideDraft(values: values, tunerIDs: tuners.map(\.id))
    }
}

struct AdministrationJellyfinGuideInventory: Sendable {
    let providers: [AdministrationJellyfinGuideProvider]
    fileprivate let tuners: [AdministrationJellyfinTuner]
    fileprivate let accountID: String

    func xmltvSeed(for provider: AdministrationJellyfinGuideProvider) -> AdministrationXMLTVGuideSeed? {
        guard provider.isXMLTV, provider.accountID == accountID,
              providers.filter({ $0.id == provider.id }).count == 1, let archive = provider.xmltvArchive,
              let values = (try? JSONSerialization.jsonObject(with: archive)) as? [String: Any] else { return nil }
        return try? AdministrationXMLTVGuideSeed(values: values, accountID: accountID, tuners: tuners, original: provider)
    }

    func schedulesDirectSettings(for provider: AdministrationJellyfinGuideProvider)
        -> AdministrationSchedulesDirectSettings? {
        guard provider.isSchedulesDirect, provider.accountID == accountID else { return nil }
        // Jellyfin's lineup endpoint resolves the provider ID case-insensitively.
        let matches = providers.filter { $0.id.caseInsensitiveCompare(provider.id) == .orderedSame }
        guard matches.count == 1, let match = matches.first, match.id.utf8.elementsEqual(provider.id.utf8),
              match.type == provider.type else { return nil }
        return match.schedulesDirectSettings
    }
}

extension ServerAdministrationClient {
    private static let listingProvidersRoute = ["LiveTv", "ListingProviders"]

    func jellyfinGuideDataInventory(isCurrent: @escaping CurrentScope = { true }) async throws
        -> AdministrationJellyfinGuideInventory {
        let configuration = try await jellyfinLiveTVConfiguration(isCurrent: isCurrent)
        return try guideInventory(from: configuration)
    }

    private func guideInventory(from configuration: [String: Any]) throws -> AdministrationJellyfinGuideInventory {
        let providers = try guideRows("ListingProviders", from: configuration).compactMap {
            try AdministrationJellyfinGuideProvider(values: $0, accountID: currentAccountID)
        }
        let tuners = try guideRows("TunerHosts", from: configuration).compactMap {
            try AdministrationJellyfinTuner(values: $0, accountID: currentAccountID)
        }
        return AdministrationJellyfinGuideInventory(providers: providers, tuners: tuners, accountID: currentAccountID)
    }

    func newJellyfinXMLTVGuideSeed(isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationXMLTVGuideSeed {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        let data = try await administrationRequest(path: Self.listingProvidersRoute + ["Default"], isCurrent: isCurrent,
                                                   cacheControl: "no-store")
        guard let seed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        let inventory = try await jellyfinGuideDataInventory(isCurrent: isCurrent)
        return try AdministrationXMLTVGuideSeed(values: seed, accountID: currentAccountID, tuners: inventory.tuners, original: nil)
    }

    func saveJellyfinXMLTVGuide(_ draft: AdministrationXMLTVGuideDraft, using seed: AdministrationXMLTVGuideSeed,
                               isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationJellyfinGuideProvider {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard seed.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }

        let originalDraft = seed.original.map { _ in seed.draft }
        let updatesAssignment = draft.changesTunerPolicy(from: originalDraft)
        let assigned = updatesAssignment && !draft.enableAllTuners
            ? seed.tuners.filter { draft.enabledTuners.contains($0.id) } : []
        let edits = try draft.edits(from: originalDraft, assignedTuners: assigned.map(\.id))
        if let original = seed.original, edits.isEmpty { return original }

        let configuration = try await jellyfinLiveTVConfiguration(isCurrent: isCurrent)
        let providers = try guideRows("ListingProviders", from: configuration)
        if updatesAssignment && !draft.enableAllTuners {
            try confirmGuideTuners(assigned, requiredCount: draft.enabledTuners.count, in: configuration)
        }

        var values: [String: Any]
        if let original = seed.original {
            let matches = providers.filter { $0["Id"] as? String == original.id }
            guard matches.count == 1, let current = matches.first, current["Type"] as? String == original.type else {
                throw AdministrationConfigurationError.changed
            }
            values = current
        } else {
            guard let defaults = try JSONSerialization.jsonObject(with: seed.archive) as? [String: Any] else {
                throw MediaServerError.invalidResponse
            }
            values = defaults
            values.removeValue(forKey: "Id")
        }
        let changed = try AdministrationConfigurationDocument.merge(edits, baseline: seed.baseline, into: &values)
        if let original = seed.original, !changed { return original }
        values["Type"] = "xmltv"
        let body = try JSONSerialization.data(withJSONObject: values, options: .sortedKeys)

        do {
            let data = try await administrationRequest(path: Self.listingProvidersRoute,
                query: [URLQueryItem(name: "ValidateListings", value: "true")], method: "POST", body: body,
                contentType: "application/json", isCurrent: isCurrent, cacheControl: "no-store")
            guard let response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let saved = try AdministrationJellyfinGuideProvider(values: response, accountID: currentAccountID),
                  saved.isXMLTV else { throw AdministrationJellyfinGuideError.unconfirmed }
            if let original = seed.original {
                guard saved.id == original.id else { throw AdministrationJellyfinGuideError.unconfirmed }
            } else if providers.contains(where: { $0["Id"] as? String == saved.id }) {
                throw AdministrationJellyfinGuideError.unconfirmed
            }
            return saved
        } catch {
            if error is CancellationError { throw error }
            if case MediaServerError.http(let status) = error, (400..<500).contains(status), status != 408 { throw error }
            throw AdministrationJellyfinGuideError.unconfirmed
        }
    }

    func removeJellyfinXMLTVGuideProvider(_ provider: AdministrationJellyfinGuideProvider,
                                         isCurrent: @escaping CurrentScope = { true }) async throws
        -> AdministrationJellyfinGuideInventory {
        guard providerKind == .jellyfin, provider.isXMLTV else { throw AdministrationConfigurationError.unsupported }
        guard provider.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }

        let configuration = try await jellyfinLiveTVConfiguration(isCurrent: isCurrent)
        let matches = try guideRows("ListingProviders", from: configuration).filter { $0["Id"] as? String == provider.id }
        guard matches.count == 1, let row = matches.first,
              let current = try AdministrationJellyfinGuideProvider(values: row, accountID: currentAccountID),
              current.matchesGuideSource(provider) else { throw AdministrationConfigurationError.changed }

        do {
            _ = try await administrationRequest(path: Self.listingProvidersRoute,
                query: [URLQueryItem(name: "id", value: current.id)], method: "DELETE", isCurrent: isCurrent,
                cacheControl: "no-store")
        } catch {
            if error is CancellationError { throw error }
            if case MediaServerError.http(let status) = error, (400..<500).contains(status), status != 404 && status != 408 {
                throw error
            }
            // An uncertain reply still permits a readback of the original listing.
        }

        do {
            let current = try await jellyfinLiveTVConfiguration(isCurrent: isCurrent)
            guard let rows = current["ListingProviders"] as? [[String: Any]],
                  rows.allSatisfy({ ($0["Id"] as? String)?.isEmpty == false && $0["Type"] is String }),
                  !rows.contains(where: { $0["Id"] as? String == provider.id }) else {
                throw AdministrationJellyfinGuideError.removalUnconfirmed
            }
            return try guideInventory(from: current)
        } catch {
            if error is CancellationError || administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationJellyfinGuideError.removalUnconfirmed
        }
    }

    private func guideRows(_ field: String, from configuration: [String: Any]) throws -> [[String: Any]] {
        guard let entries = configuration[field], !(entries is NSNull) else { return [] }
        guard let objects = entries as? [[String: Any]] else { throw MediaServerError.invalidResponse }
        return objects
    }

    private func confirmGuideTuners(_ assigned: [AdministrationJellyfinTuner], requiredCount: Int,
                                    in configuration: [String: Any]) throws {
        guard assigned.count == requiredCount else { throw AdministrationConfigurationError.changed }
        let current = try guideRows("TunerHosts", from: configuration)
        for tuner in assigned {
            let rows = current.filter { $0["Id"] as? String == tuner.id }
            guard rows.count == 1, let row = rows.first,
                  let candidate = try AdministrationJellyfinTuner(values: row, accountID: currentAccountID),
                  tuner.matchesSavedDevice(candidate) else { throw AdministrationConfigurationError.changed }
        }
    }
}

struct AdministrationJellyfinGuideDataView: View {
    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var inventory: AdministrationJellyfinGuideInventory?
    @State private var failure: LocalizedStringResource?
    @State private var revision = 0
    @State private var inventoryLoadGeneration = 0
    @State private var removalCandidate: AdministrationJellyfinGuideProvider?
    @State private var confirmingRemoval = false
    @State private var removal: Task<Void, Never>?
    @State private var refreshRequired = false

    var body: some View {
        List {
            if !isCurrent() {
                guideErrorLabel("Administrator Access Required")
            } else if let inventory {
                if let failure {
                    Section {
                        guideErrorLabel(failure)
                        if refreshRequired {
                            Button("Refresh Guide Data Providers") { revision += 1 }
                        }
                    }
                }
                if removal != nil { ProgressView("Removing guide provider…") }
                if inventory.providers.isEmpty {
                    Section { Text("No listing providers configured").foregroundStyle(.secondary) }
                }
                ForEach(Array(inventory.providers.enumerated()), id: \.offset) { _, provider in
                    Section {
                        if !refreshRequired, let seed = inventory.xmltvSeed(for: provider) {
                            editableProvider(provider, seed: seed)
                            NavigationLink {
                                AdministrationJellyfinChannelMappingsView(client: client, provider: provider, isCurrent: isCurrent)
                            } label: {
                                Label("Map Channels", systemImage: "link")
                            }
                            .accessibilityIdentifier("admin.livetv.guide.mapping.\(provider.id)")
                        } else if !refreshRequired, inventory.schedulesDirectSettings(for: provider) != nil {
                            NavigationLink {
                                AdministrationSchedulesDirectLineupsView(client: client, provider: provider, isCurrent: { isCurrent() })
                            } label: {
                                providerLabel(provider)
                            }
                            .accessibilityIdentifier("admin.livetv.guide.schedulesDirect.provider.\(provider.id)")
                        } else {
                            providerLabel(provider)
                        }
                    }
                }
                if !refreshRequired {
                    Section {
                        NavigationLink {
                            AdministrationXMLTVGuideEditor(client: client, isCurrent: isCurrent) { revision += 1 }
                        } label: {
                            Label("Add XMLTV provider", systemImage: "plus")
                        }
                        .accessibilityIdentifier("admin.livetv.guide.add")
                        NavigationLink {
                            AdministrationSchedulesDirectCountriesView(client: client, isCurrent: { isCurrent() })
                        } label: {
                            Label("Schedules Direct Countries", systemImage: "globe")
                        }
                        .accessibilityIdentifier("admin.livetv.guide.schedulesDirect.countries")
                    }
                }
                AdministrationJellyfinGuideRefreshView(client: client, isCurrent: isCurrent)
            } else if let failure {
                guideErrorLabel(failure)
            } else {
                ProgressView("Loading Guide Data Providers…")
            }
        }
        .navigationTitle("Guide Data Providers")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(!isCurrent() || removal != nil)
            }
        }
        .disabled(removal != nil)
        .alert("Delete guide provider", isPresented: $confirmingRemoval, presenting: removalCandidate) { provider in
            Button("Cancel", role: .cancel) { removalCandidate = nil }
            Button("Delete", role: .destructive) { remove(provider) }
        } message: { provider in
            let source = provider.displaySource.isEmpty ? "XMLTV" : provider.displaySource
            Text("Delete \(source) from this server?")
        }
        .task(id: revision) { await loadInventory() }
        .onDisappear { removal?.cancel() }
        #if os(iOS)
        .refreshable { await loadInventory() }
        #endif
    }

    private func editableProvider(_ provider: AdministrationJellyfinGuideProvider, seed: AdministrationXMLTVGuideSeed) -> some View {
        NavigationLink {
            AdministrationXMLTVGuideEditor(client: client, initial: seed, isCurrent: isCurrent) { revision += 1 }
        } label: {
            providerLabel(provider)
        }
        .accessibilityIdentifier("admin.livetv.guide.edit.\(provider.id)")
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            removalAction(provider).tint(.red)
        }
        #else
        .contextMenu {
            removalAction(provider, role: .destructive)
        }
        #endif
    }

    private func removalAction(_ provider: AdministrationJellyfinGuideProvider, role: ButtonRole? = nil) -> some View {
        Button(role: role) {
            guard isCurrent(), removal == nil, !refreshRequired else { return }
            removalCandidate = provider
            confirmingRemoval = true
        } label: {
            Label("Delete guide provider", systemImage: "trash")
        }
        .accessibilityIdentifier("admin.livetv.guide.delete.\(provider.id)")
    }

    private func remove(_ provider: AdministrationJellyfinGuideProvider) {
        removalCandidate = nil
        guard isCurrent(), removal == nil, !refreshRequired, let inventory,
              inventory.xmltvSeed(for: provider) != nil else { return }
        inventoryLoadGeneration += 1
        failure = nil
        removal = Task {
            defer { removal = nil }
            do {
                let remaining = try await client.removeJellyfinXMLTVGuideProvider(provider, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                self.inventory = remaining
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    self.inventory = nil
                    failure = "Administrator Access Required"
                } else if case AdministrationConfigurationError.changed = error {
                    refreshRequired = true
                    failure = "Guide provider changed on the server"
                } else if case AdministrationJellyfinGuideError.removalUnconfirmed = error {
                    refreshRequired = true
                    failure = AdministrationJellyfinGuideError.removalUnconfirmed.description
                } else {
                    failure = "Could not remove guide provider"
                }
            }
        }
    }

    private func providerLabel(_ provider: AdministrationJellyfinGuideProvider) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                switch provider.type.lowercased() {
                case "xmltv": Text("XMLTV")
                case "schedulesdirect": Text("Schedules Direct")
                case "": Text("Unknown")
                default: Text(verbatim: provider.type)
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

    private func loadInventory() async {
        guard isCurrent(), removal == nil else { return }
        inventoryLoadGeneration += 1
        let generation = inventoryLoadGeneration
        do {
            let loaded = try await client.jellyfinGuideDataInventory(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), generation == inventoryLoadGeneration else { return }
            inventory = loaded
            refreshRequired = false
            failure = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent(), generation == inventoryLoadGeneration else { return }
            inventory = nil
            failure = administrationLiveTVAccessDenied(error) ? "Administrator Access Required" : "Could not load guide data providers"
        }
    }
}

struct AdministrationXMLTVSourceFields: View {
    @Binding var draft: AdministrationXMLTVGuideDraft
    let accessibilityPrefix: String
    let browse: () -> Void

    var body: some View {
        Section {
            TextField("File or URL", text: $draft.path)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("\(accessibilityPrefix).field.Path")
            Button("Browse Server Files", systemImage: "folder", action: browse)
            .accessibilityIdentifier("\(accessibilityPrefix).browseFile")
        } footer: {
            Text("A path or URL to an XMLTV file. The server reads it and checks it for updates. You are responsible for creating and updating the file.")
        }
        Section {
            TextField("Movie categories", text: $draft.movieCategories)
                .accessibilityIdentifier("\(accessibilityPrefix).field.MovieCategories")
            TextField("Movie prefix", text: $draft.moviePrefix)
                .accessibilityIdentifier("\(accessibilityPrefix).field.MoviePrefix")
            TextField("Kids categories", text: $draft.kidsCategories)
                .accessibilityIdentifier("\(accessibilityPrefix).field.KidsCategories")
            TextField("News categories", text: $draft.newsCategories)
                .accessibilityIdentifier("\(accessibilityPrefix).field.NewsCategories")
            TextField("Sports categories", text: $draft.sportsCategories)
                .accessibilityIdentifier("\(accessibilityPrefix).field.SportsCategories")
        } footer: {
            Text("Separate multiple categories with a vertical bar.")
        }
        Section {
            TextField("User agent", text: $draft.userAgent)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("\(accessibilityPrefix).field.UserAgent")
        }
    }
}

private struct AdministrationXMLTVGuideEditor: View {
    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope
    let reload: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var seed: AdministrationXMLTVGuideSeed?
    @State private var draft: AdministrationXMLTVGuideDraft
    @State private var failure: LocalizedStringResource?
    @State private var saving: Task<Void, Never>?
    @State private var denied = false
    @State private var needsRefresh = false
    @State private var browsingFile = false

    init(client: ServerAdministrationClient, initial: AdministrationXMLTVGuideSeed? = nil,
         isCurrent: @escaping ServerAdministrationClient.CurrentScope, reload: @escaping () -> Void) {
        self.client = client
        self.isCurrent = isCurrent
        self.reload = reload
        _seed = State(initialValue: initial)
        _draft = State(initialValue: initial?.draft ?? AdministrationXMLTVGuideDraft())
    }

    private var canSave: Bool {
        guard let seed, isCurrent(), !denied, !needsRefresh, saving == nil,
              !draft.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return seed.original == nil || draft != seed.draft
    }

    var body: some View {
        Form {
            if denied || !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else if let seed {
                if let failure {
                    Section {
                        guideErrorLabel(failure)
                        if needsRefresh {
                            Button("Refresh Guide Data Providers", action: returnToInventory)
                        }
                    }
                }
                fields(tuners: seed.tuners).disabled(needsRefresh)
            } else if let failure {
                guideErrorLabel(failure)
            } else {
                ProgressView("Loading XMLTV Defaults…")
            }
        }
        .disabled(saving != nil)
        .navigationTitle("XMLTV")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!canSave)
                    .accessibilityIdentifier("admin.livetv.guide.save")
            }
        }
        .sheet(isPresented: $browsingFile) {
            if isCurrent() {
                AdministrationServerPathPicker(client: client, selection: .jellyfinFile, isCurrent: isCurrent) { selected in
                    guard browsingFile, isCurrent(), !denied, !needsRefresh else { return }
                    draft.path = selected
                    browsingFile = false
                }
            }
        }
        .task { await loadDefaults() }
        .onDisappear { saving?.cancel() }
    }

    @ViewBuilder
    private func fields(tuners: [AdministrationJellyfinTuner]) -> some View {
        AdministrationXMLTVSourceFields(draft: $draft, accessibilityPrefix: "admin.livetv.guide") {
            guard isCurrent() else { return }
            browsingFile = true
        }
        Section {
            Toggle("Enable all tuners", isOn: $draft.enableAllTuners)
                .accessibilityIdentifier("admin.livetv.guide.field.EnableAllTuners")
            if !draft.enableAllTuners {
                ForEach(Array(tuners.enumerated()), id: \.offset) { _, tuner in
                    Toggle(isOn: enabled(tuner.id)) {
                        VStack(alignment: .leading) {
                            if !tuner.draft.friendlyName.isEmpty {
                                Text(verbatim: tuner.draft.friendlyName)
                            } else if tuner.type == "m3u" {
                                Text("M3U Tuner")
                            } else {
                                Text(verbatim: tuner.type)
                            }
                            if !tuner.displaySource.isEmpty {
                                Text(verbatim: tuner.displaySource).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("admin.livetv.guide.tuner.\(tuner.id)")
                    .disabled(tuners.filter { $0.id == tuner.id }.count != 1)
                }
                if tuners.isEmpty { Text("No tuner hosts configured").foregroundStyle(.secondary) }
            }
        }
    }

    private func enabled(_ id: String) -> Binding<Bool> {
        Binding {
            draft.enabledTuners.contains(id)
        } set: { value in
            if value { draft.enabledTuners.insert(id) }
            else { draft.enabledTuners.remove(id) }
        }
    }

    private func loadDefaults() async {
        guard seed == nil, isCurrent() else { return }
        do {
            let loaded = try await client.newJellyfinXMLTVGuideSeed(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            seed = loaded
            draft = loaded.draft
            failure = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            if administrationLiveTVAccessDenied(error) { denied = true }
            else { failure = "Could not load XMLTV defaults" }
        }
    }

    private func save() {
        guard canSave, let seed else { return }
        let staged = draft
        failure = nil
        saving = Task {
            defer { saving = nil }
            do {
                _ = try await client.saveJellyfinXMLTVGuide(staged, using: seed, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                returnToInventory()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    denied = true
                    draft = AdministrationXMLTVGuideDraft()
                    self.seed = nil
                } else if case AdministrationConfigurationError.changed = error {
                    failure = "Guide provider or tuner changed on the server"
                    needsRefresh = true
                } else if let guideError = error as? AdministrationJellyfinGuideError {
                    failure = guideError.description
                    if case .unconfirmed = guideError { needsRefresh = true }
                } else {
                    failure = "Could not save guide data provider"
                }
            }
        }
    }

    private func returnToInventory() {
        reload()
        dismiss()
    }
}

private func guideErrorLabel(_ title: LocalizedStringResource) -> some View {
    Label { Text(title) } icon: { Image(systemName: "exclamationmark.circle") }
}
