import SwiftUI

enum AdministrationEmbyTunerKind: String, CaseIterable, Sendable {
    case m3u
    case hdHomeRun = "hdhomerun"

    var addTitle: LocalizedStringResource {
        switch self {
        case .m3u: "Add M3U Tuner"
        case .hdHomeRun: "Add HDHomeRun Tuner"
        }
    }

    var sourceLabel: LocalizedStringResource {
        switch self {
        case .m3u: "File or URL"
        case .hdHomeRun: "Tuner IP address"
        }
    }

    var accessibilityPrefix: String { "admin.emby.livetv.tuner.\(rawValue)" }
}

enum AdministrationEmbyTunerError: Error {
    case unavailable(AdministrationEmbyTunerKind)
    case invalidSource, invalidHDHomeRunAddress, invalidText, invalidCount, discoveryChanged, unconfirmed, removalUnconfirmed

    var description: LocalizedStringResource {
        switch self {
        case .unavailable(.m3u): "The server does not currently offer M3U tuners."
        case .unavailable(.hdHomeRun): "The server does not currently offer HDHomeRun tuners."
        case .invalidHDHomeRunAddress: "Enter a valid HDHomeRun IP address or HTTP URL."
        case .invalidSource: "Enter a server file path or HTTP URL."
        case .invalidText: "Enter a single line of text."
        case .invalidCount: "Enter a valid simultaneous connection limit."
        case .discoveryChanged: "Discovered tuner changed or is no longer available"
        case .unconfirmed: "The server did not confirm the tuner save. Refresh the tuner list before trying again."
        case .removalUnconfirmed: "The server did not confirm the tuner removal. Refresh the tuner list before trying again."
        }
    }
}

private enum AdministrationEmbyTunerField: String, CaseIterable {
    case source = "Url"
    case friendlyName = "FriendlyName"
    case userAgent = "UserAgent"
    case tunerCount = "TunerCount"
    case importFavoritesOnly = "ImportFavoritesOnly"
    case allowHardwareTranscoding = "AllowHWTranscoding"
}

struct AdministrationEmbyTunerDraft: Equatable, Sendable {
    var source = ""
    var friendlyName = ""
    var userAgent = ""
    var tunerCount = "0"
    var importFavoritesOnly = false
    var allowHardwareTranscoding = false

    init() {}

    fileprivate init(values: [String: Any]) {
        source = values["Url"] as? String ?? ""
        friendlyName = values["FriendlyName"] as? String ?? ""
        userAgent = values["UserAgent"] as? String ?? ""
        tunerCount = String(values["TunerCount"] as? Int ?? 0)
        importFavoritesOnly = values["ImportFavoritesOnly"] as? Bool ?? false
        allowHardwareTranscoding = values["AllowHWTranscoding"] as? Bool ?? false
    }

    fileprivate func edits(from original: Self?, kind: AdministrationEmbyTunerKind) throws
        -> [AdministrationEmbyTunerField: AdministrationConfigurationEdit] {
        let address = try Self.clean(source)
        switch kind {
        case .m3u:
            let url = URLComponents(string: address)
            let isWeb = ["http", "https"].contains(url?.scheme?.lowercased() ?? "") && url?.host?.isEmpty == false
            guard isWeb || administrationIsAbsoluteServerPath(address) else {
                throw AdministrationEmbyTunerError.invalidSource
            }
        case .hdHomeRun:
            guard AdministrationHDHomeRunTunerDraft.normalizedAddress(address) != nil else {
                throw AdministrationEmbyTunerError.invalidHDHomeRunAddress
            }
        }

        var edits: [AdministrationEmbyTunerField: AdministrationConfigurationEdit] = [:]
        if original?.source != source { edits[.source] = .string(address) }
        if original?.friendlyName != friendlyName {
            let name = try Self.clean(friendlyName)
            edits[.friendlyName] = name.isEmpty ? .null : .string(name)
        }
        if kind == .m3u, original?.userAgent != userAgent {
            let agent = try Self.clean(userAgent)
            edits[.userAgent] = agent.isEmpty ? .null : .string(agent)
        }
        if kind == .m3u, original?.tunerCount != tunerCount {
            let text = tunerCount.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let count = Int32(text.isEmpty ? "0" : text), count >= 0 else {
                throw AdministrationEmbyTunerError.invalidCount
            }
            edits[.tunerCount] = .integer(Int(count))
        }
        if original?.importFavoritesOnly != importFavoritesOnly {
            edits[.importFavoritesOnly] = .bool(importFavoritesOnly)
        }
        if original?.allowHardwareTranscoding != allowHardwareTranscoding {
            edits[.allowHardwareTranscoding] = .bool(allowHardwareTranscoding)
        }
        return edits
    }

    private static func clean(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.rangeOfCharacter(from: .controlCharacters) == nil else { throw AdministrationEmbyTunerError.invalidText }
        return value
    }
}

struct AdministrationEmbyDiscoveredTuner: Identifiable, Sendable {
    let deviceID: String
    let address: String
    let name: String
    fileprivate let accountID: String
    fileprivate let normalizedAddress: String

    var id: String { deviceID.lowercased() }

    fileprivate func matches(_ other: Self) -> Bool {
        deviceID.utf8.elementsEqual(other.deviceID.utf8)
            && normalizedAddress == other.normalizedAddress && accountID == other.accountID
    }
}

struct AdministrationEmbyTunerSeed: Sendable {
    let draft: AdministrationEmbyTunerDraft
    fileprivate let kind: AdministrationEmbyTunerKind
    fileprivate let original: AdministrationEmbyConfiguredTuner?
    fileprivate let discovered: AdministrationEmbyDiscoveredTuner?
    fileprivate let accountID: String
    fileprivate let deviceID: String?
    fileprivate let baseline: [AdministrationEmbyTunerField: Data]

    fileprivate init(kind: AdministrationEmbyTunerKind, original: AdministrationEmbyConfiguredTuner?,
                     accountID: String, values: [String: Any], discovered: AdministrationEmbyDiscoveredTuner? = nil) throws {
        self.kind = kind
        self.original = original
        self.discovered = discovered
        self.accountID = accountID
        deviceID = values["DeviceId"] as? String
        draft = AdministrationEmbyTunerDraft(values: values)
        baseline = original == nil ? [:] : try AdministrationConfigurationDocument.fragments(AdministrationEmbyTunerField.allCases, in: values)
    }
}

extension ServerAdministrationClient {
    func embyTunerSeed(for original: AdministrationEmbyConfiguredTuner? = nil, kind: AdministrationEmbyTunerKind,
                      isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEmbyTunerSeed {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        if let original, original.accountID != currentAccountID || original.type != kind.rawValue {
            throw CancellationError()
        }
        try await confirmEmbyTunerType(kind, isCurrent: isCurrent)
        if let original {
            let rows = try await embyTunerDocuments(isCurrent: isCurrent)
            guard let values = embyTunerRecord(original.id, kind: kind, in: rows) else {
                throw AdministrationConfigurationError.changed
            }
            if kind == .hdHomeRun {
                guard let current = AdministrationEmbyConfiguredTuner(values: values, accountID: currentAccountID),
                      current.matchesTarget(original) else { throw AdministrationConfigurationError.changed }
            }
            return try AdministrationEmbyTunerSeed(kind: kind, original: original, accountID: currentAccountID, values: values)
        }
        return try AdministrationEmbyTunerSeed(kind: kind, original: nil, accountID: currentAccountID, values: [:])
    }

    func saveEmbyTuner(_ draft: AdministrationEmbyTunerDraft, using seed: AdministrationEmbyTunerSeed,
                      isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEmbyConfiguredTuner {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        guard seed.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        if let discovered = seed.discovered, !draft.source.utf8.elementsEqual(discovered.address.utf8) {
            throw AdministrationEmbyTunerError.discoveryChanged
        }
        let edits = try draft.edits(from: seed.original == nil ? nil : seed.draft, kind: seed.kind)
        if let original = seed.original, edits.isEmpty { return original }

        try await confirmEmbyTunerType(seed.kind, isCurrent: isCurrent)
        let rows: [[String: Any]]
        var values: [String: Any] = ["Type": seed.kind.rawValue]
        if let discovered = seed.discovered {
            let current = try await confirmedEmbyDiscovery(discovered, isCurrent: isCurrent)
            rows = current.configured
            values["DeviceId"] = current.device.deviceID
        } else {
            rows = try await embyTunerDocuments(isCurrent: isCurrent)
        }
        if let original = seed.original {
            guard let current = embyTunerRecord(original.id, kind: seed.kind, in: rows),
                  (current["Url"] as? String ?? "") == seed.draft.source, current["DeviceId"] as? String == seed.deviceID else {
                throw AdministrationConfigurationError.changed
            }
            values = current
        }

        let changed = try AdministrationConfigurationDocument.merge(edits, baseline: seed.baseline, into: &values)
        if !changed, let current = AdministrationEmbyConfiguredTuner(values: values, accountID: currentAccountID) {
            return current
        }
        let body = try JSONSerialization.data(withJSONObject: values, options: .sortedKeys)
        let data: Data
        do {
            data = try await administrationRequest(path: ["LiveTv", "TunerHosts"], method: "POST", body: body,
                                                   contentType: "application/json", isCurrent: isCurrent, cacheControl: "no-store")
        } catch is CancellationError {
            throw CancellationError()
        } catch MediaServerError.http(let status) where (400..<500).contains(status) && status != 408 {
            throw MediaServerError.http(status)
        } catch {
            throw AdministrationEmbyTunerError.unconfirmed
        }
        guard let response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              response["Type"] as? String == seed.kind.rawValue,
              let id = response["Id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AdministrationEmbyTunerError.unconfirmed
        }
        if let original = seed.original {
            guard id.utf8.elementsEqual(original.id.utf8) else { throw AdministrationEmbyTunerError.unconfirmed }
        } else {
            guard !rows.contains(where: { ($0["Id"] as? String)?.caseInsensitiveCompare(id) == .orderedSame }) else {
                throw AdministrationEmbyTunerError.unconfirmed
            }
        }

        let confirmed: [String: Any]
        do {
            let saved = try await embyTunerDocuments(isCurrent: isCurrent)
            guard let row = embyTunerRecord(id, kind: seed.kind, in: saved) else {
                throw AdministrationEmbyTunerError.unconfirmed
            }
            confirmed = row
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationEmbyTunerError.unconfirmed
        }
        if seed.kind == .hdHomeRun {
            // A retargeted HDHomeRun can report new hardware while retaining the server's configuration ID.
            guard let deviceID = response["DeviceId"] as? String,
                  !deviceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let storedDeviceID = confirmed["DeviceId"] as? String,
                  storedDeviceID.utf8.elementsEqual(deviceID.utf8) else {
                throw AdministrationEmbyTunerError.unconfirmed
            }
            if let discovered = seed.discovered, !deviceID.utf8.elementsEqual(discovered.deviceID.utf8) {
                throw AdministrationEmbyTunerError.unconfirmed
            }
        }
        let fields = Array(edits.keys)
        let expected = try AdministrationConfigurationDocument.fragments(fields, in: values.filter { !($0.value is NSNull) })
        let applied = try AdministrationConfigurationDocument.fragments(fields, in: confirmed.filter { !($0.value is NSNull) })
        guard expected == applied, let tuner = AdministrationEmbyConfiguredTuner(values: confirmed, accountID: currentAccountID) else {
            throw AdministrationEmbyTunerError.unconfirmed
        }
        return tuner
    }

    func removeEmbyTuner(_ tuner: AdministrationEmbyConfiguredTuner, kind: AdministrationEmbyTunerKind,
                         isCurrent: @escaping CurrentScope = { true }) async throws -> [AdministrationEmbyConfiguredTuner] {
        guard providerKind == .emby, tuner.removalKind == kind else { throw AdministrationConfigurationError.unsupported }
        guard tuner.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let rows = try await embyTunerDocuments(requiringCompleteInventory: true, isCurrent: isCurrent)
        guard let record = embyTunerRecord(tuner.id, kind: kind, in: rows),
              let current = AdministrationEmbyConfiguredTuner(values: record, accountID: currentAccountID),
              current.matchesTarget(tuner) else { throw AdministrationConfigurationError.changed }

        do {
            _ = try await administrationRequest(
                path: ["LiveTv", "TunerHosts", "Delete"], query: [URLQueryItem(name: "Id", value: tuner.id)],
                method: "POST", isCurrent: isCurrent, cacheControl: "no-store"
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch MediaServerError.http(let status) where (400..<500).contains(status) && status != 408 {
            throw MediaServerError.http(status)
        } catch {
            // The server might have removed the tuner before the response was lost.
        }

        do {
            let remaining = try await embyTunerDocuments(requiringCompleteInventory: true, isCurrent: isCurrent)
            guard !remaining.contains(where: { ($0["Id"] as? String)?.caseInsensitiveCompare(tuner.id) == .orderedSame }) else {
                throw AdministrationEmbyTunerError.removalUnconfirmed
            }
            return remaining.compactMap { AdministrationEmbyConfiguredTuner(values: $0, accountID: currentAccountID) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationEmbyTunerError.removalUnconfirmed
        }
    }

    func embyDiscoverHDHomeRunTuners(isCurrent: @escaping CurrentScope = { true }) async throws
        -> [AdministrationEmbyDiscoveredTuner] {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        try await confirmEmbyTunerType(.hdHomeRun, isCurrent: isCurrent)
        let results = try await embyDiscoveryResults(isCurrent: isCurrent)
        guard !results.isEmpty else { return [] }
        let configured = try await embyTunerDocuments(requiringCompleteInventory: true, isCurrent: isCurrent)
        return results.filter { !isEmbyDiscoveryConfigured($0, in: configured) }
    }

    func embyDiscoveredTunerSeed(for device: AdministrationEmbyDiscoveredTuner,
                                isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEmbyTunerSeed {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        guard device.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        try await confirmEmbyTunerType(.hdHomeRun, isCurrent: isCurrent)
        let current = try await confirmedEmbyDiscovery(device, isCurrent: isCurrent).device
        return try AdministrationEmbyTunerSeed(kind: .hdHomeRun, original: nil, accountID: currentAccountID,
                                               values: ["Url": current.address, "FriendlyName": current.name],
                                               discovered: current)
    }

    private func confirmedEmbyDiscovery(_ device: AdministrationEmbyDiscoveredTuner, isCurrent: @escaping CurrentScope)
        async throws -> (device: AdministrationEmbyDiscoveredTuner, configured: [[String: Any]]) {
        let results = try await embyDiscoveryResults(isCurrent: isCurrent)
        guard let current = results.first(where: { $0.matches(device) }) else {
            throw AdministrationEmbyTunerError.discoveryChanged
        }
        let configured = try await embyTunerDocuments(requiringCompleteInventory: true, isCurrent: isCurrent)
        guard !isEmbyDiscoveryConfigured(current, in: configured) else { throw AdministrationEmbyTunerError.discoveryChanged }
        return (current, configured)
    }

    private func embyDiscoveryResults(isCurrent: @escaping CurrentScope) async throws -> [AdministrationEmbyDiscoveredTuner] {
        let data = try await administrationRequest(path: ["LiveTv", "Tuners", "Discover"],
                                                    isCurrent: isCurrent, cacheControl: "no-store")
        guard let records = try JSONSerialization.jsonObject(with: data) as? [Any] else { throw MediaServerError.invalidResponse }
        let candidates: [AdministrationEmbyDiscoveredTuner] = records.compactMap { record in
            guard let row = record as? [String: Any], row["Type"] as? String == AdministrationEmbyTunerKind.hdHomeRun.rawValue,
                  row["Id"] == nil || row["Id"] is NSNull || (row["Id"] as? String)?.isEmpty == true,
                  let deviceID = row["DeviceId"] as? String, !deviceID.isEmpty,
                  deviceID.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
                  let rawAddress = row["Url"] as? String, let address = AdministrationHDHomeRunTunerDraft.normalizedAddress(rawAddress)
            else { return nil }
            let name = (row["FriendlyName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return AdministrationEmbyDiscoveredTuner(
                deviceID: deviceID, address: rawAddress.trimmingCharacters(in: .whitespacesAndNewlines),
                name: name.rangeOfCharacter(from: .controlCharacters) == nil ? name : "",
                accountID: currentAccountID, normalizedAddress: address
            )
        }
        let byID = Dictionary(grouping: candidates, by: \.id)
        let byAddress = Dictionary(grouping: candidates, by: \.normalizedAddress)
        var seen: Set<String> = []
        return candidates.filter { candidate in
            byID[candidate.id]?.allSatisfy { $0.matches(candidate) } == true
                && byAddress[candidate.normalizedAddress]?.allSatisfy { $0.id == candidate.id } == true
                && seen.insert(candidate.id).inserted
        }
    }

    private func isEmbyDiscoveryConfigured(_ device: AdministrationEmbyDiscoveredTuner, in rows: [[String: Any]]) -> Bool {
        // Emby can still return a configured device from discovery with a null configuration ID.
        rows.contains { row in
            let sameHardware = (row["DeviceId"] as? String)?.caseInsensitiveCompare(device.deviceID) == .orderedSame
            let sameKind = (row["Type"] as? String)?.caseInsensitiveCompare(AdministrationEmbyTunerKind.hdHomeRun.rawValue) == .orderedSame
            let address = (row["Url"] as? String).flatMap(AdministrationHDHomeRunTunerDraft.normalizedAddress)
            return sameHardware || (sameKind && address == device.normalizedAddress)
        }
    }

    private func confirmEmbyTunerType(_ kind: AdministrationEmbyTunerKind, isCurrent: @escaping CurrentScope) async throws {
        let options = try await embyAdvertisedTunerTypes(isCurrent: isCurrent)
        guard options.contains(where: { $0.id == kind.rawValue }) else { throw AdministrationEmbyTunerError.unavailable(kind) }
    }

    private func embyTunerRecord(_ id: String, kind: AdministrationEmbyTunerKind, in rows: [[String: Any]]) -> [String: Any]? {
        let matches = rows.filter { ($0["Id"] as? String)?.caseInsensitiveCompare(id) == .orderedSame }
        guard matches.count == 1, let record = matches.first, let storedID = record["Id"] as? String,
              storedID.utf8.elementsEqual(id.utf8), record["Type"] as? String == kind.rawValue else { return nil }
        return record
    }
}

struct AdministrationEmbyTunerEditor: View {
    let client: ServerAdministrationClient
    let kind: AdministrationEmbyTunerKind
    let original: AdministrationEmbyConfiguredTuner?
    let discovered: AdministrationEmbyDiscoveredTuner?
    let isCurrent: ServerAdministrationClient.CurrentScope
    let didSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var seed: AdministrationEmbyTunerSeed?
    @State private var draft = AdministrationEmbyTunerDraft()
    @State private var failure: LocalizedStringResource?
    @State private var denied = false
    @State private var needsRefresh = false
    @State private var saving: Task<Void, Never>?
    @State private var browsingFile = false

    init(client: ServerAdministrationClient, kind: AdministrationEmbyTunerKind, original: AdministrationEmbyConfiguredTuner?,
         discovered: AdministrationEmbyDiscoveredTuner? = nil, isCurrent: @escaping ServerAdministrationClient.CurrentScope,
         didSave: @escaping () -> Void) {
        self.client = client
        self.kind = kind
        self.original = original
        self.discovered = discovered
        self.isCurrent = isCurrent
        self.didSave = didSave
    }

    private var canBrowseFile: Bool {
        kind == .m3u && seed != nil && isCurrent() && !denied && !needsRefresh && saving == nil
    }

    private var canSave: Bool {
        guard let seed, isCurrent(), !denied, !needsRefresh, saving == nil,
              let edits = try? draft.edits(from: original == nil ? nil : seed.draft, kind: kind) else { return false }
        return !edits.isEmpty
    }

    var body: some View {
        Form {
            if denied || !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let failure {
                    Section { Label(failure, systemImage: "exclamationmark.triangle") }
                }
                if seed != nil {
                    fields.disabled(needsRefresh || saving != nil)
                } else if failure == nil {
                    ProgressView("Loading Tuner…")
                }
            }
        }
        .navigationTitle(original == nil ? Text(kind.addTitle) : Text("Edit tuner device"))
        .navigationBarBackButtonHidden()
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .disabled(saving != nil)
                    .accessibilityIdentifier("\(kind.accessibilityPrefix).cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!canSave)
                    .accessibilityIdentifier("\(kind.accessibilityPrefix).save")
            }
        }
        .sheet(isPresented: $browsingFile) {
            if canBrowseFile {
                AdministrationServerPathPicker(client: client, selection: .embyFile, isCurrent: { isCurrent() }) { selected in
                    guard browsingFile, canBrowseFile else { return }
                    draft.source = selected
                    failure = nil
                    browsingFile = false
                }
            }
        }
        .task { await load() }
        .onDisappear { saving?.cancel() }
    }

    @ViewBuilder
    private var fields: some View {
        Section {
            TextField(text: $draft.source) { Text(kind.sourceLabel) }
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .disabled(discovered != nil)
                .accessibilityIdentifier("\(kind.accessibilityPrefix).Url")
            if kind == .m3u {
                Button("Browse Server Files", systemImage: "folder") { browsingFile = true }
                    .disabled(!canBrowseFile)
                    .accessibilityIdentifier("\(kind.accessibilityPrefix).browse")
            }
            TextField("Friendly name", text: $draft.friendlyName)
                .accessibilityIdentifier("\(kind.accessibilityPrefix).FriendlyName")
            if kind == .m3u {
                TextField("User agent", text: $draft.userAgent)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("\(kind.accessibilityPrefix).UserAgent")
                TextField("Simultaneous connection limit", text: $draft.tunerCount)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .accessibilityIdentifier("\(kind.accessibilityPrefix).TunerCount")
            }
        }
        Section {
            Toggle("Import only favorite channels", isOn: $draft.importFavoritesOnly)
                .accessibilityIdentifier("\(kind.accessibilityPrefix).ImportFavoritesOnly")
            Toggle("Allow hardware transcoding", isOn: $draft.allowHardwareTranscoding)
                .accessibilityIdentifier("\(kind.accessibilityPrefix).AllowHWTranscoding")
        }
    }

    private func load() async {
        guard seed == nil, isCurrent() else { return }
        do {
            let loaded: AdministrationEmbyTunerSeed
            if let discovered {
                loaded = try await client.embyDiscoveredTunerSeed(for: discovered, isCurrent: isCurrent)
            } else {
                loaded = try await client.embyTunerSeed(for: original, kind: kind, isCurrent: isCurrent)
            }
            guard !Task.isCancelled, isCurrent() else { return }
            seed = loaded
            draft = loaded.draft
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled, isCurrent() { show(error, fallback: "Could not load tuner device") }
        }
    }

    private func save() {
        guard canSave, let seed else { return }
        let submitted = draft
        failure = nil
        saving = Task {
            defer { saving = nil }
            do {
                _ = try await client.saveEmbyTuner(submitted, using: seed, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                dismiss()
                didSave()
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled, isCurrent() { show(error, fallback: "Could not save tuner device") }
            }
        }
    }

    private func show(_ error: any Error, fallback: LocalizedStringResource) {
        if administrationLiveTVAccessDenied(error) {
            denied = true
            seed = nil
            draft = AdministrationEmbyTunerDraft()
        } else if case AdministrationConfigurationError.changed = error {
            needsRefresh = true
            failure = "Tuner changed on the server"
        } else if let tunerError = error as? AdministrationEmbyTunerError {
            if case .discoveryChanged = tunerError { needsRefresh = true }
            if case .unconfirmed = tunerError { needsRefresh = true }
            if case .unavailable = tunerError { needsRefresh = true }
            failure = tunerError.description
        } else {
            failure = fallback
        }
    }
}
