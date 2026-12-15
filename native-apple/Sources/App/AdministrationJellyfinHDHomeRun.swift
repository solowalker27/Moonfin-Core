import Foundation
import SwiftUI

struct AdministrationHDHomeRunTunerDraft: Equatable, Sendable {
    private typealias Field = AdministrationJellyfinTunerField

    var address = ""
    var friendlyName = ""
    var maxBitrateMbps = ""
    var importFavoritesOnly = false
    var allowHWTranscoding = false

    init() {}

    init(values: [String: Any]) {
        address = values[Field.url.rawValue] as? String ?? ""
        friendlyName = values[Field.friendlyName.rawValue] as? String ?? ""
        maxBitrateMbps = Field.bitrateText(values[Field.maxBitrate.rawValue] as? Int ?? 0)
        importFavoritesOnly = values[Field.importFavoritesOnly.rawValue] as? Bool ?? false
        allowHWTranscoding = values[Field.allowHWTranscoding.rawValue] as? Bool ?? false
    }

    func edits(from original: Self?) throws -> [AdministrationJellyfinTunerField: AdministrationConfigurationEdit] {
        var changes: [Field: AdministrationConfigurationEdit] = [:]
        if original?.address != address {
            let value = try Field.singleLine(address)
            guard Self.addressComponents(value) != nil else {
                throw AdministrationJellyfinTunerError.invalidHDHomeRunAddress
            }
            changes[.url] = .string(value)
        }
        if original?.friendlyName != friendlyName {
            let name = try Field.singleLine(friendlyName)
            changes[.friendlyName] = name.isEmpty ? .null : .string(name)
        }
        if original?.maxBitrateMbps != maxBitrateMbps {
            changes[.maxBitrate] = .integer(try Field.bitrate(maxBitrateMbps))
        }
        if original?.importFavoritesOnly != importFavoritesOnly {
            changes[.importFavoritesOnly] = .bool(importFavoritesOnly)
        }
        if original?.allowHWTranscoding != allowHWTranscoding {
            changes[.allowHWTranscoding] = .bool(allowHWTranscoding)
        }
        return changes
    }

    static func normalizedAddress(_ address: String) -> String? {
        guard let value = try? Field.singleLine(address), var components = addressComponents(value) else { return nil }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        if (components.scheme == "http" && components.port == 80)
            || (components.scheme == "https" && components.port == 443) {
            components.port = nil
        }
        components.percentEncodedPath = components.percentEncodedPath.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        return components.string
    }

    private static func addressComponents(_ value: String) -> URLComponents? {
        let absolute = value.contains("://") ? value : "http://" + value
        guard value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let components = URLComponents(string: absolute), let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return components
    }
}

struct AdministrationHDHomeRunTunerEditor: View {
    let client: ServerAdministrationClient
    let original: AdministrationJellyfinTuner?
    let discovered: AdministrationJellyfinDiscoveredTuner?
    let isCurrent: ServerAdministrationClient.CurrentScope
    let reload: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: AdministrationHDHomeRunTunerDraft
    @State private var saving: Task<Void, Never>?
    @State private var failure: LocalizedStringResource?
    @State private var denied = false
    @State private var needsRefresh = false

    init(client: ServerAdministrationClient, original: AdministrationJellyfinTuner? = nil,
         discovered: AdministrationJellyfinDiscoveredTuner? = nil,
         isCurrent: @escaping ServerAdministrationClient.CurrentScope, reload: @escaping () -> Void) {
        self.client = client
        self.original = original
        self.discovered = discovered
        self.isCurrent = isCurrent
        self.reload = reload
        _draft = State(initialValue: original?.hdHomeRunDraft ?? discovered?.draft ?? AdministrationHDHomeRunTunerDraft())
    }

    private var canSave: Bool {
        guard saving == nil, !needsRefresh, !denied, isCurrent(),
              let edits = try? draft.edits(from: original?.hdHomeRunDraft) else { return false }
        return !edits.isEmpty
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
                if saving != nil, discovered != nil {
                    ProgressView("Confirming discovered tuner…")
                }
                Section {
                    LabeledContent("Tuner type") { Text("HDHomeRun") }
                    TextField("Tuner IP address", text: $draft.address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.URL)
                        #endif
                        .accessibilityIdentifier("admin.livetv.tuner.hdhomerun.address")
                        .disabled(discovered != nil)
                    TextField("Friendly name", text: $draft.friendlyName)
                        .accessibilityIdentifier("admin.livetv.tuner.hdhomerun.name")
                    LabeledContent("Fallback max streaming bitrate") {
                        HStack {
                            TextField("Fallback max streaming bitrate", text: $draft.maxBitrateMbps, prompt: Text("30"))
                                .multilineTextAlignment(.trailing)
                                #if os(iOS)
                                .keyboardType(.decimalPad)
                                #endif
                                .accessibilityIdentifier("admin.livetv.tuner.hdhomerun.bitrate")
                            Text("Mbps")
                        }
                    }
                }
                .disabled(needsRefresh)
                Section {
                    Toggle("Import only favorite channels", isOn: $draft.importFavoritesOnly)
                        .accessibilityIdentifier("admin.livetv.tuner.hdhomerun.favorites")
                    Toggle("Allow hardware transcoding", isOn: $draft.allowHWTranscoding)
                        .accessibilityIdentifier("admin.livetv.tuner.hdhomerun.hardware")
                }
                .disabled(needsRefresh)
            }
        }
        .disabled(saving != nil)
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .navigationTitle(original == nil ? Text("Add HDHomeRun Tuner") : Text("Edit HDHomeRun Tuner"))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!canSave)
                    .accessibilityIdentifier("admin.livetv.tuner.hdhomerun.save")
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
                _ = try await client.saveJellyfinHDHomeRunTuner(staged, replacing: original, discovered: discovered, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                returnToInventory()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    denied = true
                    draft = AdministrationHDHomeRunTunerDraft()
                } else if case AdministrationConfigurationError.changed = error {
                    failure = "Tuner changed on the server"
                    needsRefresh = true
                } else if let tunerError = error as? AdministrationJellyfinTunerError {
                    failure = tunerError.description
                    switch tunerError {
                    case .unconfirmed, .discoveryChanged: needsRefresh = true
                    default: break
                    }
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
