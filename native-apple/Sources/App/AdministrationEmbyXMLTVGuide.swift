import Foundation
import SwiftUI

struct AdministrationEmbyXMLTVGuideSeed: Sendable {
    let draft: AdministrationXMLTVGuideDraft
    fileprivate let original: AdministrationEmbyGuideProvider?
    fileprivate let accountID: String
    fileprivate let archive: Data
    fileprivate let baseline: [AdministrationXMLTVField: Data]

    fileprivate init(values: [String: Any], original: AdministrationEmbyGuideProvider?, accountID: String) throws {
        self.original = original
        self.accountID = accountID
        archive = try JSONSerialization.data(withJSONObject: values)
        baseline = try AdministrationConfigurationDocument.fragments(AdministrationXMLTVField.allCases, in: values)
        draft = AdministrationXMLTVGuideDraft(values: values, tunerIDs: [])
    }

    fileprivate func edits(for candidate: AdministrationXMLTVGuideDraft) throws
        -> [AdministrationXMLTVField: AdministrationConfigurationEdit] {
        let path = candidate.path.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URLComponents(string: path)
        let isHTTP = ["http", "https"].contains(url?.scheme?.lowercased() ?? "") && url?.host?.isEmpty == false
        guard isHTTP || administrationIsAbsoluteServerPath(path) else { throw AdministrationJellyfinGuideError.sourceRequired }
        return try candidate.edits(from: original == nil ? nil : draft, assignedTuners: []).filter {
            $0.key != .enableAllTuners && $0.key != .enabledTuners
        }
    }
}

extension ServerAdministrationClient {
    private static let embyXMLTVRoute = ["LiveTv", "ListingProviders"]

    func embyXMLTVGuideSeed(for original: AdministrationEmbyGuideProvider? = nil,
                          isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEmbyXMLTVGuideSeed {
        guard providerKind == .emby, original?.isXMLTV != false else { throw AdministrationConfigurationError.unsupported }
        if let original, original.accountID != currentAccountID { throw CancellationError() }
        try await confirmEmbyXMLTVType(isCurrent: isCurrent)
        let values: [String: Any]
        if let original {
            let rows = try await embyGuideProviderRows(requiringCompleteInventory: true, isCurrent: isCurrent)
            guard let stored = embyXMLTVRecord(original.id, in: rows),
                  let current = AdministrationEmbyGuideProvider(row: stored, accountID: currentAccountID),
                  current.matchesXMLTVSource(original) else { throw AdministrationConfigurationError.changed }
            values = stored
        } else {
            let data = try await administrationRequest(path: Self.embyXMLTVRoute + ["Default"],
                                                        isCurrent: isCurrent, cacheControl: "no-store")
            guard let defaults = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  defaults["Id"] == nil || defaults["Id"] is NSNull || (defaults["Id"] as? String)?.isEmpty == true
            else { throw MediaServerError.invalidResponse }
            values = defaults
        }
        return try AdministrationEmbyXMLTVGuideSeed(values: values, original: original, accountID: currentAccountID)
    }

    func saveEmbyXMLTVGuide(_ draft: AdministrationXMLTVGuideDraft, using seed: AdministrationEmbyXMLTVGuideSeed,
                          isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEmbyGuideProvider {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        guard seed.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let edits = try seed.edits(for: draft)
        try await confirmEmbyXMLTVType(isCurrent: isCurrent)
        let rows = try await embyGuideProviderRows(requiringCompleteInventory: true, isCurrent: isCurrent)
        var values: [String: Any]
        if let original = seed.original {
            guard let stored = embyXMLTVRecord(original.id, in: rows),
                  let current = AdministrationEmbyGuideProvider(row: stored, accountID: currentAccountID),
                  current.matchesXMLTVSource(original) else { throw AdministrationConfigurationError.changed }
            values = stored
            guard try AdministrationConfigurationDocument.merge(edits, baseline: seed.baseline, into: &values)
            else { return current }
        } else {
            guard let defaults = try? JSONSerialization.jsonObject(with: seed.archive) as? [String: Any] else {
                throw MediaServerError.invalidResponse
            }
            values = defaults
            values.removeValue(forKey: "Id")
            _ = try AdministrationConfigurationDocument.merge(edits, baseline: seed.baseline, into: &values)
        }
        values["Type"] = AdministrationEmbyGuideType.xmltv.rawValue
        let body = try JSONSerialization.data(withJSONObject: values, options: .sortedKeys)
        let data: Data
        do {
            data = try await administrationRequest(path: Self.embyXMLTVRoute,
                query: [URLQueryItem(name: "ValidateListings", value: "true")], method: "POST", body: body,
                contentType: "application/json", isCurrent: isCurrent, cacheControl: "no-store")
        } catch is CancellationError {
            throw CancellationError()
        } catch MediaServerError.http(let status) where (400..<500).contains(status) && status != 408 {
            throw MediaServerError.http(status)
        } catch {
            throw AdministrationJellyfinGuideError.unconfirmed
        }
        guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let saved = AdministrationEmbyGuideProvider(row: response, accountID: currentAccountID),
              saved.isXMLTV else { throw AdministrationJellyfinGuideError.unconfirmed }
        if let original = seed.original {
            guard saved.id.utf8.elementsEqual(original.id.utf8) else { throw AdministrationJellyfinGuideError.unconfirmed }
        } else {
            guard !rows.contains(where: { ($0["Id"] as? String)?.caseInsensitiveCompare(saved.id) == .orderedSame })
            else { throw AdministrationJellyfinGuideError.unconfirmed }
        }

        do {
            let inventory = try await embyGuideProviderRows(requiringCompleteInventory: true, isCurrent: isCurrent)
            guard let row = embyXMLTVRecord(saved.id, in: inventory),
                  let confirmed = AdministrationEmbyGuideProvider(row: row, accountID: currentAccountID),
                  confirmed.matchesXMLTVSource(saved) else { throw AdministrationJellyfinGuideError.unconfirmed }

            let fields = Array(Set(edits.keys).union([.path]))
            let requested = try AdministrationConfigurationDocument.fragments(fields, in: values.filter { !($0.value is NSNull) })
            let applied = try AdministrationConfigurationDocument.fragments(fields, in: row.filter { !($0.value is NSNull) })
            guard requested == applied else { throw AdministrationJellyfinGuideError.unconfirmed }
            return confirmed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationJellyfinGuideError.unconfirmed
        }
    }

    func removeEmbyXMLTVGuide(_ provider: AdministrationEmbyGuideProvider,
                            isCurrent: @escaping CurrentScope = { true }) async throws -> [AdministrationEmbyGuideProvider] {
        guard providerKind == .emby, provider.isXMLTV else { throw AdministrationConfigurationError.unsupported }
        guard provider.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        guard provider.hasStoredXMLTVPath else { throw AdministrationConfigurationError.changed }
        let rows = try await embyGuideProviderRows(requiringCompleteInventory: true, isCurrent: isCurrent)
        guard let stored = embyXMLTVRecord(provider.id, in: rows),
              let current = AdministrationEmbyGuideProvider(row: stored, accountID: currentAccountID),
              current.hasStoredXMLTVPath, current.matchesXMLTVSource(provider) else { throw AdministrationConfigurationError.changed }

        do {
            _ = try await administrationRequest(path: Self.embyXMLTVRoute + ["Delete"],
                query: [URLQueryItem(name: "Id", value: current.id)], method: "POST",
                isCurrent: isCurrent, cacheControl: "no-store")
        } catch is CancellationError {
            throw CancellationError()
        } catch MediaServerError.http(let status) where (400..<500).contains(status) && status != 404 && status != 408 {
            throw MediaServerError.http(status)
        } catch {
            // A lost acknowledgement may follow an applied removal.
        }

        do {
            let remaining = try await embyGuideProviderRows(requiringCompleteInventory: true, isCurrent: isCurrent)
            guard !remaining.contains(where: { ($0["Id"] as? String)?.caseInsensitiveCompare(current.id) == .orderedSame })
            else { throw AdministrationJellyfinGuideError.removalUnconfirmed }
            return remaining.compactMap { AdministrationEmbyGuideProvider(row: $0, accountID: currentAccountID) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if administrationLiveTVAccessDenied(error) { throw error }
            throw AdministrationJellyfinGuideError.removalUnconfirmed
        }
    }

    private func confirmEmbyXMLTVType(isCurrent: @escaping CurrentScope) async throws {
        guard try await embyAdvertisedGuideTypes(isCurrent: isCurrent).contains(.xmltv)
        else { throw AdministrationConfigurationError.changed }
    }

    private func embyXMLTVRecord(_ id: String, in rows: [[String: Any]]) -> [String: Any]? {
        let matches = rows.filter { ($0["Id"] as? String)?.caseInsensitiveCompare(id) == .orderedSame }
        guard matches.count == 1, let row = matches.first, let storedID = row["Id"] as? String,
              storedID.utf8.elementsEqual(id.utf8), row["Type"] as? String == AdministrationEmbyGuideType.xmltv.rawValue
        else { return nil }
        return row
    }
}

struct AdministrationEmbyXMLTVGuideEditor: View {
    let client: ServerAdministrationClient
    let original: AdministrationEmbyGuideProvider?
    let isCurrent: ServerAdministrationClient.CurrentScope
    let refresh: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var seed: AdministrationEmbyXMLTVGuideSeed?
    @State private var draft = AdministrationXMLTVGuideDraft()
    @State private var failure: LocalizedStringResource?
    @State private var denied = false
    @State private var needsRefresh = false
    @State private var browsingFile = false
    @State private var saving: Task<Void, Never>?

    private var canSave: Bool {
        guard let seed, isCurrent(), !denied, !needsRefresh, saving == nil, let edits = try? seed.edits(for: draft)
        else { return false }
        return !edits.isEmpty
    }

    var body: some View {
        Form {
            if denied || !isCurrent() {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let failure {
                    Section {
                        Label(failure, systemImage: "exclamationmark.circle")
                        if needsRefresh {
                            Button("Refresh Guide Data Providers", action: returnToInventory)
                        }
                    }
                }
                if seed != nil {
                    AdministrationXMLTVSourceFields(draft: $draft, accessibilityPrefix: "admin.emby.livetv.guide") {
                        guard isCurrent() else { return }
                        browsingFile = true
                    }
                    .disabled(needsRefresh || saving != nil)
                } else if failure == nil {
                    ProgressView("Loading XMLTV Defaults…")
                }
            }
        }
        .navigationTitle("XMLTV")
        .navigationBarBackButtonHidden()
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .disabled(saving != nil)
                    .accessibilityIdentifier("admin.emby.livetv.guide.xmltv.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!canSave)
                    .accessibilityIdentifier("admin.emby.livetv.guide.xmltv.save")
            }
        }
        .sheet(isPresented: $browsingFile) {
            if isCurrent() {
                AdministrationServerPathPicker(client: client, selection: .embyFile, isCurrent: isCurrent) { selected in
                    guard browsingFile, isCurrent(), !denied, !needsRefresh else { return }
                    draft.path = selected
                    browsingFile = false
                }
            }
        }
        .task { await load() }
        .onDisappear { saving?.cancel() }
    }

    private func load() async {
        guard seed == nil, isCurrent() else { return }
        do {
            let loaded = try await client.embyXMLTVGuideSeed(for: original, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            seed = loaded
            draft = loaded.draft
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            show(error, fallback: "Could not load XMLTV defaults")
        }
    }

    private func save() {
        guard canSave, let seed else { return }
        let staged = draft
        failure = nil
        saving = Task {
            defer { saving = nil }
            do {
                _ = try await client.saveEmbyXMLTVGuide(staged, using: seed, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                returnToInventory()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                show(error, fallback: "Could not save guide data provider")
            }
        }
    }

    private func show(_ error: any Error, fallback: LocalizedStringResource) {
        if administrationLiveTVAccessDenied(error) {
            denied = true
            seed = nil
            draft = AdministrationXMLTVGuideDraft()
        } else if case AdministrationConfigurationError.changed = error {
            failure = "Guide provider or tuner changed on the server"
            needsRefresh = true
        } else if let guideError = error as? AdministrationJellyfinGuideError {
            failure = guideError.description
            if case .unconfirmed = guideError { needsRefresh = true }
        } else {
            failure = fallback
        }
    }

    private func returnToInventory() {
        refresh()
        dismiss()
    }
}
