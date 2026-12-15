import SwiftUI

enum AdministrationEmbyM3UTunerError: Error {
    case unavailable, invalidSource, invalidText, invalidCount, unconfirmed, removalUnconfirmed

    var description: LocalizedStringResource {
        switch self {
        case .unavailable: "The server does not currently offer M3U tuners."
        case .invalidSource: "Enter a server file path or HTTP URL."
        case .invalidText: "Enter a single line of text."
        case .invalidCount: "Enter a valid simultaneous connection limit."
        case .unconfirmed: "The server did not confirm the tuner save. Refresh the tuner list before trying again."
        case .removalUnconfirmed: "The server did not confirm the tuner removal. Refresh the tuner list before trying again."
        }
    }
}

private enum AdministrationEmbyM3UTunerField: String, CaseIterable {
    case source = "Url"
    case friendlyName = "FriendlyName"
    case userAgent = "UserAgent"
    case tunerCount = "TunerCount"
    case importFavoritesOnly = "ImportFavoritesOnly"
    case allowHardwareTranscoding = "AllowHWTranscoding"
}

struct AdministrationEmbyM3UTunerDraft: Equatable, Sendable {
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

    fileprivate func edits(from original: Self?) throws
        -> [AdministrationEmbyM3UTunerField: AdministrationConfigurationEdit] {
        let address = try Self.clean(source)
        let url = URLComponents(string: address)
        let isWeb = ["http", "https"].contains(url?.scheme?.lowercased() ?? "") && url?.host?.isEmpty == false
        guard isWeb || administrationIsAbsoluteServerPath(address) else {
            throw AdministrationEmbyM3UTunerError.invalidSource
        }

        var edits: [AdministrationEmbyM3UTunerField: AdministrationConfigurationEdit] = [:]
        if original?.source != source { edits[.source] = .string(address) }
        if original?.friendlyName != friendlyName {
            let name = try Self.clean(friendlyName)
            edits[.friendlyName] = name.isEmpty ? .null : .string(name)
        }
        if original?.userAgent != userAgent {
            let agent = try Self.clean(userAgent)
            edits[.userAgent] = agent.isEmpty ? .null : .string(agent)
        }
        if original?.tunerCount != tunerCount {
            let text = tunerCount.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let count = Int32(text.isEmpty ? "0" : text), count >= 0 else {
                throw AdministrationEmbyM3UTunerError.invalidCount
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
        guard value.rangeOfCharacter(from: .controlCharacters) == nil else { throw AdministrationEmbyM3UTunerError.invalidText }
        return value
    }
}

struct AdministrationEmbyM3UTunerSeed: Sendable {
    let draft: AdministrationEmbyM3UTunerDraft
    fileprivate let original: AdministrationEmbyConfiguredTuner?
    fileprivate let accountID: String
    fileprivate let deviceID: String?
    fileprivate let baseline: [AdministrationEmbyM3UTunerField: Data]

    fileprivate init(original: AdministrationEmbyConfiguredTuner?, accountID: String, values: [String: Any]) throws {
        self.original = original
        self.accountID = accountID
        deviceID = values["DeviceId"] as? String
        draft = AdministrationEmbyM3UTunerDraft(values: values)
        baseline = try AdministrationConfigurationDocument.fragments(AdministrationEmbyM3UTunerField.allCases, in: values)
    }
}

extension ServerAdministrationClient {
    private static let embyM3UType = "m3u"

    func embyM3UTunerSeed(for original: AdministrationEmbyConfiguredTuner? = nil,
                         isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEmbyM3UTunerSeed {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        if let original, original.accountID != currentAccountID || !original.isM3U { throw CancellationError() }
        try await confirmEmbyM3UType(isCurrent: isCurrent)
        if let original {
            let rows = try await embyTunerDocuments(isCurrent: isCurrent)
            guard let values = embyM3URecord(original.id, in: rows) else { throw AdministrationConfigurationError.changed }
            return try AdministrationEmbyM3UTunerSeed(original: original, accountID: currentAccountID, values: values)
        }
        return try AdministrationEmbyM3UTunerSeed(original: nil, accountID: currentAccountID, values: [:])
    }

    func saveEmbyM3UTuner(_ draft: AdministrationEmbyM3UTunerDraft, using seed: AdministrationEmbyM3UTunerSeed,
                         isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEmbyConfiguredTuner {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        guard seed.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let edits = try draft.edits(from: seed.original == nil ? nil : seed.draft)
        if let original = seed.original, edits.isEmpty { return original }

        try await confirmEmbyM3UType(isCurrent: isCurrent)
        let rows = try await embyTunerDocuments(isCurrent: isCurrent)
        var values: [String: Any] = ["Type": Self.embyM3UType]
        if let original = seed.original {
            guard let current = embyM3URecord(original.id, in: rows),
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
            throw AdministrationEmbyM3UTunerError.unconfirmed
        }
        guard let response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              response["Type"] as? String == Self.embyM3UType,
              let id = response["Id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AdministrationEmbyM3UTunerError.unconfirmed
        }
        if let original = seed.original {
            guard id.utf8.elementsEqual(original.id.utf8) else { throw AdministrationEmbyM3UTunerError.unconfirmed }
        } else {
            guard !rows.contains(where: { ($0["Id"] as? String)?.caseInsensitiveCompare(id) == .orderedSame }) else {
                throw AdministrationEmbyM3UTunerError.unconfirmed
            }
        }

        let confirmed: [String: Any]
        do {
            let saved = try await embyTunerDocuments(isCurrent: isCurrent)
            guard let row = embyM3URecord(id, in: saved) else { throw AdministrationEmbyM3UTunerError.unconfirmed }
            confirmed = row
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationEmbyM3UTunerError.unconfirmed
        }
        let fields = Array(edits.keys)
        let expected = try AdministrationConfigurationDocument.fragments(fields, in: values.filter { !($0.value is NSNull) })
        let applied = try AdministrationConfigurationDocument.fragments(fields, in: confirmed.filter { !($0.value is NSNull) })
        guard expected == applied, let tuner = AdministrationEmbyConfiguredTuner(values: confirmed, accountID: currentAccountID) else {
            throw AdministrationEmbyM3UTunerError.unconfirmed
        }
        return tuner
    }

    func removeEmbyM3UTuner(_ tuner: AdministrationEmbyConfiguredTuner,
                           isCurrent: @escaping CurrentScope = { true }) async throws -> [AdministrationEmbyConfiguredTuner] {
        guard providerKind == .emby, tuner.isM3U else { throw AdministrationConfigurationError.unsupported }
        guard tuner.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let rows = try await embyTunerDocuments(requiringCompleteInventory: true, isCurrent: isCurrent)
        guard let record = embyM3URecord(tuner.id, in: rows),
              let current = AdministrationEmbyConfiguredTuner(values: record, accountID: currentAccountID),
              current.matchesRemovalTarget(tuner) else { throw AdministrationConfigurationError.changed }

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
                throw AdministrationEmbyM3UTunerError.removalUnconfirmed
            }
            return remaining.compactMap { AdministrationEmbyConfiguredTuner(values: $0, accountID: currentAccountID) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationEmbyM3UTunerError.removalUnconfirmed
        }
    }

    private func confirmEmbyM3UType(isCurrent: @escaping CurrentScope) async throws {
        let options = try await embyAdvertisedTunerTypes(isCurrent: isCurrent)
        guard options.contains(where: { $0.id == Self.embyM3UType }) else { throw AdministrationEmbyM3UTunerError.unavailable }
    }

    private func embyM3URecord(_ id: String, in rows: [[String: Any]]) -> [String: Any]? {
        let matches = rows.filter { ($0["Id"] as? String)?.caseInsensitiveCompare(id) == .orderedSame }
        guard matches.count == 1, let record = matches.first, let storedID = record["Id"] as? String,
              storedID.utf8.elementsEqual(id.utf8), record["Type"] as? String == Self.embyM3UType else { return nil }
        return record
    }
}

struct AdministrationEmbyM3UTunerEditor: View {
    let client: ServerAdministrationClient
    let original: AdministrationEmbyConfiguredTuner?
    let isCurrent: ServerAdministrationClient.CurrentScope
    let didSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var seed: AdministrationEmbyM3UTunerSeed?
    @State private var draft = AdministrationEmbyM3UTunerDraft()
    @State private var failure: LocalizedStringResource?
    @State private var denied = false
    @State private var needsRefresh = false
    @State private var saving: Task<Void, Never>?
    @State private var browsingFile = false

    private var canBrowseFile: Bool {
        seed != nil && isCurrent() && !denied && !needsRefresh && saving == nil
    }

    private var canSave: Bool {
        guard let seed, isCurrent(), !denied, !needsRefresh, saving == nil,
              let edits = try? draft.edits(from: original == nil ? nil : seed.draft) else { return false }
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
        .navigationTitle(original == nil ? "Add M3U Tuner" : "Edit tuner device")
        .navigationBarBackButtonHidden()
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .disabled(saving != nil)
                    .accessibilityIdentifier("admin.emby.livetv.tuner.m3u.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!canSave)
                    .accessibilityIdentifier("admin.emby.livetv.tuner.m3u.save")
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
            TextField("File or URL", text: $draft.source)
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .accessibilityIdentifier("admin.emby.livetv.tuner.m3u.Url")
            Button("Browse Server Files", systemImage: "folder") { browsingFile = true }
                .disabled(!canBrowseFile)
                .accessibilityIdentifier("admin.emby.livetv.tuner.m3u.browse")
            TextField("Friendly name", text: $draft.friendlyName)
                .accessibilityIdentifier("admin.emby.livetv.tuner.m3u.FriendlyName")
            TextField("User agent", text: $draft.userAgent)
                .autocorrectionDisabled()
                .accessibilityIdentifier("admin.emby.livetv.tuner.m3u.UserAgent")
            TextField("Simultaneous connection limit", text: $draft.tunerCount)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .accessibilityIdentifier("admin.emby.livetv.tuner.m3u.TunerCount")
        }
        Section {
            Toggle("Import only favorite channels", isOn: $draft.importFavoritesOnly)
                .accessibilityIdentifier("admin.emby.livetv.tuner.m3u.ImportFavoritesOnly")
            Toggle("Allow hardware transcoding", isOn: $draft.allowHardwareTranscoding)
                .accessibilityIdentifier("admin.emby.livetv.tuner.m3u.AllowHWTranscoding")
        }
    }

    private func load() async {
        guard seed == nil, isCurrent() else { return }
        do {
            let loaded = try await client.embyM3UTunerSeed(for: original, isCurrent: isCurrent)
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
                _ = try await client.saveEmbyM3UTuner(submitted, using: seed, isCurrent: isCurrent)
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
            draft = AdministrationEmbyM3UTunerDraft()
        } else if case AdministrationConfigurationError.changed = error {
            needsRefresh = true
            failure = "Tuner changed on the server"
        } else if let tunerError = error as? AdministrationEmbyM3UTunerError {
            if case .unconfirmed = tunerError { needsRefresh = true }
            if case .unavailable = tunerError { needsRefresh = true }
            failure = tunerError.description
        } else {
            failure = fallback
        }
    }
}
