import Foundation
import SwiftUI

enum AdministrationGeneralField: String, CaseIterable, Sendable {
    case serverName = "ServerName"
    case displayLanguage = "UICulture"
    case metadataLanguage = "PreferredMetadataLanguage"
    case metadataCountry = "MetadataCountryCode"
    case quickConnect = "QuickConnectAvailable"
    case banner = "BannerText"

    fileprivate func accepts(_ edit: AdministrationConfigurationEdit) -> Bool {
        switch (self, edit) {
        case (.quickConnect, .bool), (.banner, .omit):
            return true
        case (.banner, .string(let text)):
            return !text.isEmpty
        case (.serverName, .string), (.displayLanguage, .string), (.metadataLanguage, .string), (.metadataCountry, .string):
            return true
        default:
            return false
        }
    }
}

struct AdministrationGeneralConfiguration: Sendable {
    let fields: Set<AdministrationGeneralField>
    fileprivate let accountID: String
    fileprivate let baseline: [AdministrationGeneralField: Data]

    fileprivate init(accountID: String, fields: Set<AdministrationGeneralField>, values: [String: Any]) throws {
        self.accountID = accountID
        self.fields = fields
        baseline = try AdministrationConfigurationDocument.fragments(AdministrationGeneralField.allCases, in: values)
    }

    var quickConnect: Bool { value(.quickConnect) ?? false }

    func text(_ field: AdministrationGeneralField) -> String { value(field) ?? "" }

    private func value<T: Decodable>(_ field: AdministrationGeneralField) -> T? {
        guard let fragment = baseline[field] else { return nil }
        return try? JSONDecoder().decode(T.self, from: fragment)
    }
}

struct AdministrationGeneralOption: Identifiable, Equatable, Sendable {
    let code: String
    let title: String
    var id: String { code }
}

struct AdministrationGeneralSettings: Sendable {
    let configuration: AdministrationGeneralConfiguration
    let options: [AdministrationGeneralField: [AdministrationGeneralOption]]
}

extension ServerAdministrationClient {
    private static let generalPath = ["System", "Configuration"]
    var supportsGeneralSettings: Bool { providerKind == .jellyfin || providerKind == .emby }

    func generalSettings(isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationGeneralSettings {
        guard supportsGeneralSettings else { throw AdministrationConfigurationError.unsupported }
        let values = try await readAdministrationConfiguration(Self.generalPath, isCurrent: isCurrent)
        let fields = try await generalFields(in: values, isCurrent: isCurrent)
        let configuration = try AdministrationGeneralConfiguration(accountID: currentAccountID, fields: fields, values: values)
        async let display = generalOptions("Options", codeKeys: ["Value"], titleKeys: ["Name", "Value"], isCurrent: isCurrent)
        async let languages = metadataLanguageOptions(isCurrent: isCurrent)
        async let countries = metadataCountryOptions(isCurrent: isCurrent)
        let (displayChoices, languageChoices, countryChoices) = try await (display, languages, countries)
        guard !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        return AdministrationGeneralSettings(configuration: configuration,
                                             options: [.displayLanguage: displayChoices, .metadataLanguage: languageChoices,
                                                       .metadataCountry: countryChoices])
    }

    func saveGeneralSettings(_ edits: [AdministrationGeneralField: AdministrationConfigurationEdit],
                             from previous: AdministrationGeneralConfiguration,
                             isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationGeneralConfiguration {
        guard supportsGeneralSettings else { throw AdministrationConfigurationError.unsupported }
        guard previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        guard edits.allSatisfy({ previous.fields.contains($0.key) && $0.key.accepts($0.value) }) else {
            throw AdministrationConfigurationError.unsupported
        }
        guard !edits.isEmpty else { return previous }
        var values = try await readAdministrationConfiguration(Self.generalPath, isCurrent: isCurrent)
        let fields = try await generalFields(in: values, isCurrent: isCurrent)
        guard fields.isSuperset(of: edits.keys) else { throw AdministrationConfigurationError.changed }
        if try AdministrationConfigurationDocument.merge(edits, baseline: previous.baseline, into: &values) {
            try await postAdministrationConfiguration(values, to: Self.generalPath, isCurrent: isCurrent)
        }
        return try AdministrationGeneralConfiguration(accountID: currentAccountID, fields: fields, values: values)
    }

    private func generalFields(in values: [String: Any], isCurrent: @escaping CurrentScope) async throws -> Set<AdministrationGeneralField> {
        var fields: Set<AdministrationGeneralField> = [.serverName, .displayLanguage, .metadataLanguage, .metadataCountry]
        if providerKind == .jellyfin, values[AdministrationGeneralField.quickConnect.rawValue] != nil {
            fields.insert(.quickConnect)
        }
        if providerKind == .emby,
           let data = try await optionalGeneralData(["System", "Info"], isCurrent: isCurrent),
           let version = (try? JSONDecoder().decode(AdministrationSystem.self, from: data))?.version,
           AdministrationPluginVersion.compare(version, "4.10.0.4") != .orderedAscending {
            fields.insert(.banner)
        }
        return fields
    }

    func metadataLanguageOptions(isCurrent: @escaping CurrentScope, cacheControl: String? = nil) async throws -> [AdministrationGeneralOption] {
        try await generalOptions("Cultures", codeKeys: ["TwoLetterISOLanguageName", "ThreeLetterISOLanguageName"],
                                 titleKeys: ["DisplayName", "Name"], isCurrent: isCurrent, cacheControl: cacheControl)
    }

    func metadataCountryOptions(isCurrent: @escaping CurrentScope, cacheControl: String? = nil) async throws -> [AdministrationGeneralOption] {
        try await generalOptions("Countries", codeKeys: ["TwoLetterISORegionName", "Name"],
                                 titleKeys: ["DisplayName", "Name"], isCurrent: isCurrent, cacheControl: cacheControl)
    }

    private func generalOptions(_ section: String, codeKeys: [String], titleKeys: [String], isCurrent: @escaping CurrentScope,
                                cacheControl: String? = nil) async throws -> [AdministrationGeneralOption] {
        guard let data = try await optionalGeneralData(["Localization", section], isCurrent: isCurrent, cacheControl: cacheControl),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        var used: Set<String> = []
        return entries.compactMap { entry in
            guard let row = entry as? [String: Any],
                  let code = codeKeys.compactMap({ row[$0] as? String }).first, !code.isEmpty,
                  let title = titleKeys.compactMap({ row[$0] as? String }).first, !title.isEmpty,
                  used.insert(code).inserted else { return nil }
            return AdministrationGeneralOption(code: code, title: title)
        }
    }

    private func optionalGeneralData(_ path: [String], isCurrent: @escaping CurrentScope, cacheControl: String? = nil) async throws -> Data? {
        do {
            return try await administrationRequest(path: path, isCurrent: isCurrent, cacheControl: cacheControl)
        } catch MediaServerError.http(let status) where status == 401 || status == 403 {
            throw MediaServerError.http(status)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }
}

struct AdministrationGeneralSettingsView: View {
    private typealias Field = AdministrationGeneralField
    private enum Issue: Equatable {
        case permission, changed, loadFailed, saveFailed

        var title: LocalizedStringResource {
            switch self {
            case .permission: "Administrator Access Required"
            case .changed: "General Settings Changed on the Server"
            case .loadFailed: "Couldn’t Load General Settings"
            case .saveFailed: "Couldn’t Save General Settings"
            }
        }

        init(_ error: any Error, saving: Bool) {
            if case MediaServerError.http(let status) = error, status == 401 || status == 403 { self = .permission }
            else if case AdministrationConfigurationError.changed = error { self = .changed }
            else { self = saving ? .saveFailed : .loadFailed }
        }
    }

    private enum DiscardAction { case back, revert, reload }

    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope

    @Environment(\.dismiss) private var dismiss
    @State private var original: AdministrationGeneralConfiguration?
    @State private var options: [Field: [AdministrationGeneralOption]] = [:]
    @State private var text: [Field: String] = [:]
    @State private var quickConnect = false
    @State private var saved = false
    @State private var issue: Issue?
    @State private var saving: Task<Void, Never>?
    @State private var revision = 0
    @State private var discard: DiscardAction?

    private var edits: [Field: AdministrationConfigurationEdit] {
        guard let original else { return [:] }
        var changes: [Field: AdministrationConfigurationEdit] = [:]
        for field in original.fields {
            if field == .quickConnect {
                if quickConnect != original.quickConnect { changes[field] = .bool(quickConnect) }
            } else {
                let proposed = text[field, default: ""]
                if proposed != original.text(field) {
                    changes[field] = field == .banner && proposed.isEmpty ? .omit : .string(proposed)
                }
            }
        }
        return changes
    }

    var body: some View {
        Form {
            if isCurrent() {
                if let issue { errorSection(issue) }
                if saved && edits.isEmpty { Label("General Settings Saved", systemImage: "checkmark.circle") }
                if let original {
                    Section("Server") {
                        textField(.serverName, LocalizedStringResource("Server name"))
                        language(.displayLanguage, LocalizedStringResource("Preferred display language"))
                        if original.fields.contains(.quickConnect) {
                            Toggle("Enable Quick Connect", isOn: $quickConnect)
                                .accessibilityIdentifier("admin.general.field.QuickConnectAvailable")
                        }
                        if original.fields.contains(.banner) {
                            VStack(alignment: .leading, spacing: 6) {
                                textField(.banner, LocalizedStringResource("Home screen banner text"))
                                Text("Shown to every user on their home screen")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(saving != nil)
                    Section("Metadata") {
                        language(.metadataLanguage, LocalizedStringResource("Preferred metadata language"))
                        language(.metadataCountry, LocalizedStringResource("Preferred metadata country"))
                    }
                    .disabled(saving != nil)
                } else if issue == nil {
                    ProgressView("Loading Settings…")
                }
            }
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .navigationTitle("General Settings")
        .navigationBarBackButtonHidden(!edits.isEmpty)
        .toolbar {
            if original != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(edits.isEmpty || saving != nil || !isCurrent())
                        .accessibilityIdentifier("admin.general.save")
                }
            }
            if !edits.isEmpty {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", systemImage: "chevron.backward") { discard = .back }
                        .disabled(saving != nil)
                }
                ToolbarItem(placement: discardPlacement) {
                    Button("Discard Changes", role: .destructive) { discard = .revert }
                        .disabled(saving != nil)
                }
            }
        }
        .confirmationDialog("Discard General Settings Changes?", isPresented: Binding(
            get: { discard != nil }, set: { if !$0 { discard = nil } }
        ), titleVisibility: .visible) {
            let action = discard
            Button("Discard Changes", role: .destructive) {
                switch action {
                case .back: dismiss()
                case .reload: reload()
                case .revert:
                    if let original { present(original) }
                    saved = false
                case nil: break
                }
            }
            Button("Keep Editing", role: .cancel) {}
        }
        .task(id: revision) { await load() }
        .onDisappear { saving?.cancel() }
    }

    private var discardPlacement: ToolbarItemPlacement {
        #if os(tvOS)
        .automatic
        #else
        .secondaryAction
        #endif
    }

    @ViewBuilder private func language(_ field: Field, _ title: LocalizedStringResource) -> some View {
        if let choices = options[field], !choices.isEmpty {
            let current = text[field, default: ""]
            Picker(selection: textBinding(field)) {
                Text("Default").tag("")
                ForEach(choices) { choice in Text(choice.title).tag(choice.code) }
                if !current.isEmpty, !choices.contains(where: { $0.code == current }) {
                    Text(current).tag(current)
                }
            } label: {
                Text(title)
            }
            #if os(iOS)
            .pickerStyle(.menu)
            #endif
            .accessibilityIdentifier("admin.general.field.\(field.rawValue)")
        } else {
            textField(field, title)
        }
    }

    private func textField(_ field: Field, _ title: LocalizedStringResource) -> some View {
        let languageCode = field == .displayLanguage || field == .metadataLanguage || field == .metadataCountry
        return TextField(text: textBinding(field)) { Text(title) }
            #if os(iOS)
            .textInputAutocapitalization(languageCode ? .never : .sentences)
            .autocorrectionDisabled(languageCode)
            #endif
            .accessibilityIdentifier("admin.general.field.\(field.rawValue)")
    }

    private func textBinding(_ field: Field) -> Binding<String> {
        Binding(get: { text[field, default: ""] }, set: { text[field] = $0 })
    }

    private func errorSection(_ issue: Issue) -> some View {
        Section {
            Label { Text(issue.title) } icon: { Image(systemName: issue == .permission ? "lock" : "exclamationmark.circle") }
            if original == nil {
                Button("Retry", action: reload)
            } else if issue == .changed {
                Button("Reload Settings") { discard = .reload }
            }
        }
    }

    private func present(_ configuration: AdministrationGeneralConfiguration) {
        text = Dictionary(uniqueKeysWithValues: configuration.fields.filter { $0 != .quickConnect }.map { ($0, configuration.text($0)) })
        quickConnect = configuration.quickConnect
        original = configuration
        issue = nil
    }

    private func reload() {
        original = nil
        issue = nil
        saved = false
        revision += 1
    }

    private func load() async {
        guard original == nil, isCurrent() else { return }
        do {
            let result = try await client.generalSettings(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            options = result.options
            present(result.configuration)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            issue = Issue(error, saving: false)
        }
    }

    private func save() {
        let changes = edits
        guard let original, saving == nil, !changes.isEmpty, isCurrent() else { return }
        issue = nil
        saved = false
        saving = Task {
            defer { saving = nil }
            do {
                let updated = try await client.saveGeneralSettings(changes, from: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                present(updated)
                saved = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                let failure = Issue(error, saving: true)
                if failure == .permission { self.original = nil }
                issue = failure
            }
        }
    }
}
