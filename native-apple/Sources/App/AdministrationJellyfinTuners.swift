import Foundation
import SwiftUI

enum AdministrationJellyfinTunerError: Error {
    case sourceRequired, invalidText, invalidCount, invalidBitrate, m3uUnavailable, unconfirmed, removalUnconfirmed

    var description: LocalizedStringResource {
        switch self {
        case .sourceRequired: "Enter a file or URL."
        case .invalidText: "Enter each text value on one line."
        case .invalidCount: "Enter a whole connection limit of zero or more."
        case .invalidBitrate: "Enter a fallback bitrate between 0 and 2147.483647 Mbps."
        case .m3uUnavailable: "The server does not currently offer M3U tuners."
        case .unconfirmed: "The server did not confirm the tuner save. Refresh the tuner list before trying again."
        case .removalUnconfirmed: "The server did not confirm the tuner removal. Refresh the tuner list before trying again."
        }
    }
}

private enum AdministrationM3UTunerField: String, CaseIterable {
    case url = "Url"
    case friendlyName = "FriendlyName"
    case userAgent = "UserAgent"
    case deviceID = "DeviceId"
    case tunerCount = "TunerCount"
    case maxBitrate = "FallbackMaxStreamingBitrate"
    case allowFmp4 = "AllowFmp4TranscodingContainer"
    case allowStreamSharing = "AllowStreamSharing"
    case enableLooping = "EnableStreamLooping"
    case ignoreDts = "IgnoreDts"
    case readAtNativeFramerate = "ReadAtNativeFramerate"
}

struct AdministrationM3UTunerDraft: Equatable, Sendable {
    var url = ""
    var friendlyName = ""
    var userAgent = ""
    var tunerCount = ""
    var maxBitrateMbps = ""
    var allowFmp4 = false
    var allowStreamSharing = true
    var enableLooping = false
    var ignoreDts = true
    var readAtNativeFramerate = true

    init() {}

    fileprivate init(values: [String: Any]) {
        url = values[AdministrationM3UTunerField.url.rawValue] as? String ?? ""
        friendlyName = values[AdministrationM3UTunerField.friendlyName.rawValue] as? String ?? ""
        userAgent = values[AdministrationM3UTunerField.userAgent.rawValue] as? String ?? ""
        tunerCount = String(values[AdministrationM3UTunerField.tunerCount.rawValue] as? Int ?? 0)
        let bitrate = values[AdministrationM3UTunerField.maxBitrate.rawValue] as? Int ?? 0
        if bitrate <= 0 { maxBitrateMbps = "30" }
        else if bitrate.isMultiple(of: 1_000_000) { maxBitrateMbps = String(bitrate / 1_000_000) }
        else { maxBitrateMbps = String(Double(bitrate) / 1_000_000) }
        allowFmp4 = values[AdministrationM3UTunerField.allowFmp4.rawValue] as? Bool ?? false
        allowStreamSharing = values[AdministrationM3UTunerField.allowStreamSharing.rawValue] as? Bool ?? true
        enableLooping = values[AdministrationM3UTunerField.enableLooping.rawValue] as? Bool ?? false
        ignoreDts = values[AdministrationM3UTunerField.ignoreDts.rawValue] as? Bool ?? true
        readAtNativeFramerate = values[AdministrationM3UTunerField.readAtNativeFramerate.rawValue] as? Bool ?? true
    }

    private var flags: [AdministrationM3UTunerField: Bool] {
        [.allowFmp4: allowFmp4, .allowStreamSharing: allowStreamSharing, .enableLooping: enableLooping,
         .ignoreDts: ignoreDts, .readAtNativeFramerate: readAtNativeFramerate]
    }

    fileprivate func edits(from original: Self?) throws -> [AdministrationM3UTunerField: AdministrationConfigurationEdit] {
        let source = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw AdministrationJellyfinTunerError.sourceRequired }
        var edits: [AdministrationM3UTunerField: AdministrationConfigurationEdit] = [:]
        if original?.url != url {
            edits[.url] = .string(try singleLine(source))
        }
        if original?.friendlyName != friendlyName {
            let name = try singleLine(friendlyName)
            edits[.friendlyName] = name.isEmpty ? .null : .string(name)
        }
        if original?.userAgent != userAgent {
            let agent = try singleLine(userAgent)
            edits[.userAgent] = agent.isEmpty ? .null : .string(agent)
        }
        if original?.tunerCount != tunerCount {
            let text = tunerCount.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let count = Int32(text.isEmpty ? "0" : text), count >= 0 else {
                throw AdministrationJellyfinTunerError.invalidCount
            }
            edits[.tunerCount] = .integer(Int(count))
        }
        if original?.maxBitrateMbps != maxBitrateMbps {
            let text = maxBitrateMbps.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
            guard let rate = Double(text.isEmpty ? "30" : text), rate >= 0,
                  let bits = Int32(exactly: (rate * 1_000_000).rounded()) else {
                throw AdministrationJellyfinTunerError.invalidBitrate
            }
            edits[.maxBitrate] = .integer(Int(bits))
        }
        for (field, value) in flags where original?.flags[field] != value {
            edits[field] = .bool(value)
        }
        return edits
    }

    private func singleLine(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AdministrationJellyfinTunerError.invalidText
        }
        return value
    }
}

struct AdministrationJellyfinTuner: Identifiable, Sendable {
    let id: String
    let type: String
    let draft: AdministrationM3UTunerDraft
    fileprivate let accountID: String
    fileprivate let baseline: [AdministrationM3UTunerField: Data]

    var displaySource: String { administrationLiveTVDisplayLocation(draft.url) }

    func matchesSavedDevice(_ other: Self) -> Bool {
        id == other.id && type == other.type && accountID == other.accountID
            && baseline[.deviceID] == other.baseline[.deviceID] && baseline[.url] == other.baseline[.url]
    }

    init?(values: [String: Any], accountID: String) throws {
        guard let id = values["Id"] as? String, !id.isEmpty, let type = values["Type"] as? String else { return nil }
        self.id = id
        self.type = type
        self.accountID = accountID
        draft = AdministrationM3UTunerDraft(values: values)
        baseline = try AdministrationConfigurationDocument.fragments(AdministrationM3UTunerField.allCases, in: values)
    }
}

struct AdministrationJellyfinTunerInventory: Sendable {
    let hosts: [AdministrationJellyfinTuner]
    let supportsM3U: Bool

    func canEdit(_ tuner: AdministrationJellyfinTuner) -> Bool {
        supportsM3U && tuner.type == "m3u" && canRemove(tuner)
    }

    func canRemove(_ tuner: AdministrationJellyfinTuner) -> Bool {
        !tuner.type.isEmpty && hosts.filter { $0.id == tuner.id }.count == 1
    }
}

extension ServerAdministrationClient {
    private static let tunerRoute = ["LiveTv", "TunerHosts"]

    func jellyfinTunerAdministration(isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationJellyfinTunerInventory {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        let rows = try await jellyfinTunerRows(isCurrent: isCurrent)
        let hosts = try rows.compactMap { try AdministrationJellyfinTuner(values: $0, accountID: currentAccountID) }
        let advertised: Bool
        do { advertised = try await supportsJellyfinM3U(isCurrent: isCurrent) }
        catch {
            if error is CancellationError { throw error }
            if case MediaServerError.http(let status) = error, status == 401 || status == 403 { throw error }
            advertised = false
        }
        return AdministrationJellyfinTunerInventory(hosts: hosts, supportsM3U: advertised)
    }

    func saveJellyfinM3UTuner(_ draft: AdministrationM3UTunerDraft, replacing original: AdministrationJellyfinTuner?,
                             isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationJellyfinTuner {
        guard providerKind == .jellyfin, original == nil || original?.type == "m3u" else {
            throw AdministrationConfigurationError.unsupported
        }
        guard !Task.isCancelled, await isCurrent(), original == nil || original?.accountID == currentAccountID else {
            throw CancellationError()
        }
        let edits = try draft.edits(from: original?.draft)
        if let original, edits.isEmpty { return original }
        guard try await supportsJellyfinM3U(isCurrent: isCurrent) else { throw AdministrationJellyfinTunerError.m3uUnavailable }
        var values: [String: Any]
        if let original {
            let rows = try await jellyfinTunerRows(isCurrent: isCurrent)
            let matches = rows.filter { $0["Id"] as? String == original.id }
            guard matches.count == 1, let row = matches.first,
                  let current = try AdministrationJellyfinTuner(values: row, accountID: currentAccountID),
                  current.type == original.type, current.baseline[.deviceID] == original.baseline[.deviceID] else {
                throw AdministrationConfigurationError.changed
            }
            values = row
        } else {
            values = ["Type": "m3u", "DeviceId": NSNull(), "ImportFavoritesOnly": false, "AllowHWTranscoding": false]
        }
        let changed = try AdministrationConfigurationDocument.merge(edits, baseline: original?.baseline ?? [:], into: &values)
        if let original, !changed { return original }
        let payload = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        do {
            let data = try await administrationRequest(path: Self.tunerRoute, method: "POST", body: payload,
                                                       contentType: "application/json", isCurrent: isCurrent, cacheControl: "no-store")
            guard let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let saved = try AdministrationJellyfinTuner(values: document, accountID: currentAccountID),
                  saved.type == "m3u", original == nil || saved.id == original?.id else {
                throw AdministrationJellyfinTunerError.unconfirmed
            }
            return saved
        } catch {
            if error is CancellationError { throw error }
            if case MediaServerError.http(let status) = error, (400..<500).contains(status), status != 408 { throw error }
            throw AdministrationJellyfinTunerError.unconfirmed
        }
    }

    func removeJellyfinTuner(_ tuner: AdministrationJellyfinTuner, isCurrent: @escaping CurrentScope = { true }) async throws -> [AdministrationJellyfinTuner] {
        guard providerKind == .jellyfin, !tuner.type.isEmpty else { throw AdministrationConfigurationError.unsupported }
        guard tuner.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let rows = try await jellyfinTunerRows(isCurrent: isCurrent)
        let matches = rows.filter { $0["Id"] as? String == tuner.id }
        let identity: [AdministrationM3UTunerField] = [.deviceID, .url, .friendlyName]
        guard matches.count == 1, let row = matches.first,
              let current = try AdministrationJellyfinTuner(values: row, accountID: currentAccountID),
              current.type == tuner.type, identity.allSatisfy({ current.baseline[$0] == tuner.baseline[$0] }) else {
            throw AdministrationConfigurationError.changed
        }
        do {
            _ = try await administrationRequest(path: Self.tunerRoute, query: [URLQueryItem(name: "id", value: tuner.id)],
                                                method: "DELETE", isCurrent: isCurrent, cacheControl: "no-store")
        } catch {
            if error is CancellationError { throw error }
            if case MediaServerError.http(let status) = error, (400..<500).contains(status), status != 408 { throw error }
            // The server may have applied the removal before the connection failed.
        }
        do {
            let remaining = try await jellyfinTunerRows(requiringCompleteInventory: true, isCurrent: isCurrent)
            guard !remaining.contains(where: { $0["Id"] as? String == tuner.id }) else {
                throw AdministrationJellyfinTunerError.removalUnconfirmed
            }
            return try remaining.compactMap { try AdministrationJellyfinTuner(values: $0, accountID: currentAccountID) }
        } catch {
            if error is CancellationError || administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationJellyfinTunerError.removalUnconfirmed
        }
    }

    func jellyfinLiveTVConfiguration(isCurrent: @escaping CurrentScope) async throws -> [String: Any] {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        let data = try await administrationRequest(path: ["System", "Configuration", "livetv"],
                                                   isCurrent: isCurrent, cacheControl: "no-store")
        guard let configuration = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        return configuration
    }

    private func jellyfinTunerRows(requiringCompleteInventory: Bool = false,
                                   isCurrent: @escaping CurrentScope) async throws -> [[String: Any]] {
        let configuration = try await jellyfinLiveTVConfiguration(isCurrent: isCurrent)
        guard let stored = configuration["TunerHosts"], !(stored is NSNull) else {
            if requiringCompleteInventory { throw MediaServerError.invalidResponse }
            return []
        }
        guard let hosts = stored as? [Any] else { throw MediaServerError.invalidResponse }
        let rows = hosts.compactMap { $0 as? [String: Any] }
        let complete = rows.count == hosts.count && rows.allSatisfy {
            ($0["Id"] as? String)?.isEmpty == false && $0["Type"] is String
        }
        if requiringCompleteInventory, !complete { throw MediaServerError.invalidResponse }
        return rows
    }

    private func supportsJellyfinM3U(isCurrent: @escaping CurrentScope) async throws -> Bool {
        struct TunerType: Decodable {
            let id: String?
            enum CodingKeys: String, CodingKey { case id = "Id" }
        }
        do {
            let data = try await administrationRequest(path: Self.tunerRoute + ["Types"], isCurrent: isCurrent)
            return (try? JSONDecoder().decode([TunerType].self, from: data))?.contains { $0.id == "m3u" } == true
        } catch MediaServerError.http(404) {
            return false
        }
    }
}

struct AdministrationJellyfinTunersView: View {
    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var inventory: AdministrationJellyfinTunerInventory?
    @State private var failure: LocalizedStringResource?
    @State private var revision = 0
    @State private var removalCandidate: AdministrationJellyfinTuner?
    @State private var confirmingRemoval = false
    @State private var removal: Task<Void, Never>?
    @State private var refreshRequired = false
    @State private var inventoryLoadGeneration = 0

    var body: some View {
        List {
            if !isCurrent() {
                unavailable("Administrator Access Required")
            } else if let inventory {
                if let failure {
                    Section {
                        unavailable(failure)
                        if refreshRequired {
                            Button("Refresh Tuner List") { revision += 1 }
                        }
                    }
                }
                if removal != nil { ProgressView("Removing tuner device…") }
                Section {
                    if inventory.hosts.isEmpty {
                        Text("No tuner hosts configured").foregroundStyle(.secondary)
                    }
                    ForEach(Array(inventory.hosts.enumerated()), id: \.offset) { _, tuner in
                        inventoryRow(tuner, inventory: inventory)
                    }
                }
                if inventory.supportsM3U && !refreshRequired {
                    Section {
                        NavigationLink {
                            AdministrationM3UTunerEditor(client: client, isCurrent: isCurrent) { revision += 1 }
                        } label: {
                            Label("Add tuner device", systemImage: "plus")
                        }
                        .accessibilityIdentifier("admin.livetv.tuner.add")
                    }
                }
            } else if let failure {
                unavailable(failure)
            } else {
                ProgressView("Loading Tuners…")
            }
        }
        .navigationTitle("Tuner Devices")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .disabled(!isCurrent() || removal != nil)
            }
        }
        .disabled(removal != nil)
        .alert("Delete tuner device", isPresented: $confirmingRemoval, presenting: removalCandidate) { tuner in
            Button("Cancel", role: .cancel) { removalCandidate = nil }
            Button("Delete", role: .destructive) { remove(tuner) }
        } message: { tuner in
            let name = tuner.draft.friendlyName.isEmpty ? tuner.displaySource : tuner.draft.friendlyName
            Text("Delete \(name.isEmpty ? tuner.type : name) from this server?")
        }
        .task(id: revision) { await loadInventory() }
        .onDisappear { removal?.cancel() }
        #if os(iOS)
        .refreshable { await loadInventory() }
        #endif
    }

    private func inventoryRow(_ tuner: AdministrationJellyfinTuner, inventory: AdministrationJellyfinTunerInventory) -> some View {
        Group {
            if inventory.canEdit(tuner) && !refreshRequired {
                NavigationLink {
                    AdministrationM3UTunerEditor(client: client, original: tuner, isCurrent: isCurrent) { revision += 1 }
                } label: {
                    tunerRow(tuner)
                }
                .accessibilityIdentifier("admin.livetv.tuner.edit.\(tuner.id)")
            } else {
                tunerRow(tuner)
                    #if os(tvOS)
                    .focusable(inventory.canRemove(tuner) && !refreshRequired)
                    #endif
            }
        }
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if inventory.canRemove(tuner) && !refreshRequired {
                removalAction(tuner)
                    .tint(.red)
            }
        }
        #else
        .contextMenu {
            if inventory.canRemove(tuner) && !refreshRequired {
                removalAction(tuner, role: .destructive)
            }
        }
        #endif
    }

    private func removalAction(_ tuner: AdministrationJellyfinTuner, role: ButtonRole? = nil) -> some View {
        Button(role: role) {
            guard isCurrent(), removal == nil, !refreshRequired else { return }
            removalCandidate = tuner
            confirmingRemoval = true
        } label: {
            Label("Delete tuner device", systemImage: "trash")
        }
        .accessibilityIdentifier("admin.livetv.tuner.delete.\(tuner.id)")
    }

    private func remove(_ tuner: AdministrationJellyfinTuner) {
        removalCandidate = nil
        guard isCurrent(), removal == nil, !refreshRequired, let inventory, inventory.canRemove(tuner) else { return }
        inventoryLoadGeneration += 1
        failure = nil
        removal = Task {
            defer { removal = nil }
            do {
                let remaining = try await client.removeJellyfinTuner(tuner, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                self.inventory = AdministrationJellyfinTunerInventory(hosts: remaining, supportsM3U: inventory.supportsM3U)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    self.inventory = nil
                    failure = "Administrator Access Required"
                } else if case AdministrationConfigurationError.changed = error {
                    refreshRequired = true
                    failure = "Tuner changed on the server"
                } else if case AdministrationJellyfinTunerError.removalUnconfirmed = error {
                    refreshRequired = true
                    failure = AdministrationJellyfinTunerError.removalUnconfirmed.description
                } else {
                    failure = "Could not remove tuner device"
                }
            }
        }
    }

    private func tunerRow(_ tuner: AdministrationJellyfinTuner) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                if !tuner.draft.friendlyName.isEmpty { Text(verbatim: tuner.draft.friendlyName) }
                else if tuner.type == "m3u" { Text("M3U Tuner") }
                else { Text(verbatim: tuner.type) }
                if !tuner.displaySource.isEmpty {
                    Text(verbatim: tuner.displaySource)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } icon: {
            Image(systemName: "tv")
        }
    }

    private func unavailable(_ title: LocalizedStringResource) -> some View {
        Label { Text(title) } icon: { Image(systemName: "exclamationmark.circle") }
    }

    private func loadInventory() async {
        guard isCurrent(), removal == nil else { return }
        inventoryLoadGeneration += 1
        let generation = inventoryLoadGeneration
        do {
            let loaded = try await client.jellyfinTunerAdministration(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), inventoryLoadGeneration == generation else { return }
            inventory = loaded
            refreshRequired = false
            failure = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent(), inventoryLoadGeneration == generation else { return }
            inventory = nil
            failure = administrationLiveTVAccessDenied(error) ? "Administrator Access Required" : "Could not load tuner devices"
        }
    }
}

private struct AdministrationM3UTunerEditor: View {
    let client: ServerAdministrationClient
    let original: AdministrationJellyfinTuner?
    let isCurrent: ServerAdministrationClient.CurrentScope
    let reload: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: AdministrationM3UTunerDraft
    @State private var saving: Task<Void, Never>?
    @State private var failure: LocalizedStringResource?
    @State private var denied = false
    @State private var needsRefresh = false
    @State private var browsingFile = false

    init(client: ServerAdministrationClient, original: AdministrationJellyfinTuner? = nil,
         isCurrent: @escaping ServerAdministrationClient.CurrentScope, reload: @escaping () -> Void) {
        self.client = client
        self.original = original
        self.isCurrent = isCurrent
        self.reload = reload
        _draft = State(initialValue: original?.draft ?? AdministrationM3UTunerDraft())
    }

    private var canSave: Bool {
        guard saving == nil, !needsRefresh, !denied, isCurrent(),
              let edits = try? draft.edits(from: original?.draft) else { return false }
        return !edits.isEmpty
    }

    private var canBrowseFile: Bool {
        saving == nil && !needsRefresh && !denied && isCurrent()
    }

    private var title: LocalizedStringResource {
        original == nil ? "Add tuner device" : "Edit tuner device"
    }

    var body: some View {
        Form {
            if denied || !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let failure {
                    Section {
                        Label { Text(failure) } icon: { Image(systemName: "exclamationmark.circle") }
                        if needsRefresh {
                            Button("Refresh Tuner List", action: returnToInventory)
                        }
                    }
                }
                Section {
                    LabeledContent("Tuner type") { Text("M3U Tuner") }
                        .accessibilityIdentifier("admin.livetv.tuner.type.m3u")
                    TextField("File or URL", text: $draft.url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("admin.livetv.tuner.field.Url")
                    Button("Browse Server Files", systemImage: "folder") {
                        guard canBrowseFile else { return }
                        browsingFile = true
                    }
                    .disabled(!canBrowseFile)
                    .accessibilityIdentifier("admin.livetv.tuner.browseFile")
                    TextField("Friendly name", text: $draft.friendlyName)
                        .accessibilityIdentifier("admin.livetv.tuner.field.FriendlyName")
                    TextField("User agent", text: $draft.userAgent)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("admin.livetv.tuner.field.UserAgent")
                }
                Section {
                    TextField("Simultaneous connection limit", text: $draft.tunerCount, prompt: Text("0"))
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .accessibilityIdentifier("admin.livetv.tuner.field.TunerCount")
                    Text("The maximum number of streams the tuner allows at once. Set to 0 for unlimited.").font(.footnote).foregroundStyle(.secondary)
                    LabeledContent("Fallback max streaming bitrate") {
                        HStack {
                            TextField("Fallback max streaming bitrate", text: $draft.maxBitrateMbps, prompt: Text("30"))
                                #if os(iOS)
                                .keyboardType(.decimalPad)
                                #endif
                                .multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("admin.livetv.tuner.field.FallbackMaxStreamingBitrate")
                            Text("Mbps")
                        }
                    }
                }
                Section {
                    Toggle("Allow fMP4 transcoding container", isOn: $draft.allowFmp4)
                    Toggle("Allow stream sharing", isOn: $draft.allowStreamSharing)
                    Toggle("Enable stream looping", isOn: $draft.enableLooping)
                    Toggle("Ignore DTS", isOn: $draft.ignoreDts)
                    Toggle("Read input at native frame rate", isOn: $draft.readAtNativeFramerate)
                }
                .disabled(saving != nil || needsRefresh)
            }
        }
        .disabled(saving != nil)
        .navigationTitle(Text(title))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!canSave)
                    .accessibilityIdentifier("admin.livetv.tuner.save")
            }
        }
        .sheet(isPresented: $browsingFile) {
            if canBrowseFile {
                AdministrationServerPathPicker(client: client, selection: .jellyfinFile, isCurrent: isCurrent) { selected in
                    guard browsingFile, canBrowseFile else { return }
                    draft.url = selected
                    browsingFile = false
                }
            }
        }
        .onDisappear { saving?.cancel() }
    }

    private func save() {
        guard canSave else { return }
        let staged = draft
        failure = nil
        saving = Task {
            defer { saving = nil }
            do {
                _ = try await client.saveJellyfinM3UTuner(staged, replacing: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                returnToInventory()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    denied = true
                    draft = AdministrationM3UTunerDraft()
                } else if case AdministrationConfigurationError.changed = error {
                    failure = "Tuner changed on the server"
                    needsRefresh = true
                } else if let tunerError = error as? AdministrationJellyfinTunerError {
                    failure = tunerError.description
                    if case .unconfirmed = tunerError { needsRefresh = true }
                } else {
                    failure = "Could not save tuner device"
                }
            }
        }
    }

    private func returnToInventory() {
        reload()
        dismiss()
    }
}

func administrationLiveTVAccessDenied(_ error: any Error) -> Bool {
    if case MediaServerError.http(let status) = error { return status == 401 || status == 403 }
    return false
}


func administrationLiveTVDisplayLocation(_ value: String) -> String {
    guard var address = URLComponents(string: value), address.host != nil else { return value }
    address.user = nil
    address.password = nil
    address.query = nil
    address.fragment = nil
    return address.string ?? ""
}
