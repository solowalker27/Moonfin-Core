import Foundation
import SwiftUI

struct AdministrationBrandingConfiguration: Sendable {
    fileprivate enum Field: String, Hashable, Sendable {
        case disclaimer = "LoginDisclaimer"
        case customCSS = "CustomCss"
        case splash = "SplashscreenEnabled"
    }

    fileprivate let accountID: String
    fileprivate var fields: [Field: Data]

    var disclaimer: String { value(.disclaimer) ?? "" }
    var customCSS: String { value(.customCSS) ?? "" }
    var splashEnabled: Bool { value(.splash) ?? false }

    fileprivate init(accountID: String, from configuration: [String: Any]) throws {
        self.accountID = accountID
        fields = [:]
        for field in [Field.disclaimer, .customCSS, .splash] {
            if let value = configuration[field.rawValue] {
                fields[field] = try Self.fragment(value)
            }
        }
    }

    fileprivate static func fragment(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
    }

    private func value<T: Decodable>(_ field: Field) -> T? {
        guard let data = fields[field] else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

enum AdministrationBrandingEdits: Sendable {
    case website(disclaimer: String?, customCSS: String?)
    case splash(enabled: Bool)

    fileprivate var changes: [AdministrationBrandingConfiguration.Field: Any] {
        switch self {
        case .website(let disclaimer, let customCSS):
            var changes: [AdministrationBrandingConfiguration.Field: Any] = [:]
            if let disclaimer { changes[.disclaimer] = disclaimer }
            if let customCSS { changes[.customCSS] = customCSS }
            return changes
        case .splash(let enabled):
            return [.splash: enabled]
        }
    }
}

enum AdministrationBrandingError: Error {
    case unsupported
    case changed
}

extension ServerAdministrationClient {
    private static let brandingPath = ["System", "Configuration", "branding"]
    var supportsBranding: Bool { providerKind == .jellyfin || providerKind == .emby }

    func brandingConfiguration(isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationBrandingConfiguration {
        let configuration = try await readBranding(isCurrent: isCurrent)
        return try AdministrationBrandingConfiguration(accountID: currentAccountID, from: configuration)
    }

    func saveBranding(_ edits: AdministrationBrandingEdits, from previous: AdministrationBrandingConfiguration,
                      isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationBrandingConfiguration {
        guard supportsBranding else { throw AdministrationBrandingError.unsupported }
        if case .splash = edits, providerKind != .jellyfin { throw AdministrationBrandingError.unsupported }
        guard previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        let changes = edits.changes
        guard !changes.isEmpty else { return previous }

        var configuration = try await readBranding(isCurrent: isCurrent)
        let fresh = try AdministrationBrandingConfiguration(accountID: currentAccountID, from: configuration)
        var updated = fresh
        for (field, proposed) in changes {
            let value = try AdministrationBrandingConfiguration.fragment(proposed)
            if fresh.fields[field] == value { continue }
            guard fresh.fields[field] == previous.fields[field] else { throw AdministrationBrandingError.changed }
            configuration[field.rawValue] = proposed
            updated.fields[field] = value
        }

        guard updated.fields != fresh.fields else { return fresh }
        let body = try JSONSerialization.data(withJSONObject: configuration, options: .sortedKeys)
        _ = try await administrationRequest(path: Self.brandingPath, method: "POST", body: body,
                                            contentType: "application/json", isCurrent: isCurrent)
        return updated
    }

    private func readBranding(isCurrent: @escaping CurrentScope) async throws -> [String: Any] {
        guard supportsBranding else { throw AdministrationBrandingError.unsupported }
        let data = try await administrationRequest(path: Self.brandingPath, isCurrent: isCurrent)
        guard let configuration = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        return configuration
    }
}

struct AdministrationBrandingView: View {
    private typealias Field = AdministrationBrandingConfiguration.Field
    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?
    @State private var original: AdministrationBrandingConfiguration?
    @State private var disclaimer = ""
    @State private var customCSS = ""
    @State private var splashEnabled = false
    @State private var notice: LocalizedStringResource?
    @State private var issue: Issue?
    @State private var task: Task<Void, Never>?
    @State private var splashAssetBusy = false
    @State private var revision = 0
    @State private var discardAction: DiscardAction?

    private enum DiscardAction { case back, reload }

    private enum Issue: Equatable {
        case permission, changed, loadFailed, saveFailed

        var title: LocalizedStringResource {
            switch self {
            case .permission: "Administrator Access Required"
            case .changed: "Branding Changed on the Server"
            case .loadFailed: "Couldn’t Load Branding"
            case .saveFailed: "Couldn’t Save Branding"
            }
        }

        init(_ error: any Error, saving: Bool) {
            if case MediaServerError.http(let status) = error, status == 401 || status == 403 { self = .permission }
            else if case AdministrationBrandingError.changed = error { self = .changed }
            else { self = saving ? .saveFailed : .loadFailed }
        }
    }

    private var webEdits: AdministrationBrandingEdits {
        .website(disclaimer: disclaimer == original?.disclaimer ? nil : disclaimer,
                 customCSS: customCSS == original?.customCSS ? nil : customCSS)
    }

    private var splashEdited: Bool { original.map { $0.splashEnabled != splashEnabled } ?? false }

    private var hasEdits: Bool { original != nil && (!webEdits.changes.isEmpty || splashEdited) }

    var body: some View {
        Form {
            if isCurrent() {
                if let issue { errorSection(issue) }
                if let notice { Label { Text(notice) } icon: { Image(systemName: "checkmark.circle") } }
                if original != nil {
                    if client.providerKind == .jellyfin { splashSection }
                    Section("Web client") {
                        editor(.disclaimer, LocalizedStringResource("Login disclaimer"), text: $disclaimer)
                        editor(.customCSS, LocalizedStringResource("Custom CSS"), text: $customCSS)
                    }
                    .disabled(task != nil)
                } else if issue == nil {
                    ProgressView("Loading Branding…")
                }
            }
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .navigationTitle("Branding")
        .navigationBarBackButtonHidden(hasEdits)
        .toolbar {
            if original != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(webEdits, notice: "Branding Saved") }
                        .disabled(task != nil || splashAssetBusy || webEdits.changes.isEmpty || !isCurrent())
                        .accessibilityIdentifier("admin.branding.save")
                }
            }
            if hasEdits {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", systemImage: "chevron.backward") { discardAction = .back }
                        .disabled(task != nil)
                }
            }
            #if os(iOS)
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedField = nil }
                    .accessibilityIdentifier("admin.branding.keyboard.done")
            }
            #endif
        }
        .confirmationDialog("Discard Branding Changes?", isPresented: Binding(
            get: { discardAction != nil },
            set: { if !$0 { discardAction = nil } }
        ), titleVisibility: .visible) {
            let action = discardAction
            Button("Discard Changes", role: .destructive) {
                if action == .back { dismiss() }
                if action == .reload { reload() }
            }
            Button("Keep Editing", role: .cancel) {}
        }
        .task(id: revision) { await load() }
        .onDisappear { task?.cancel() }
    }

    private var splashSection: some View {
        Section("Splash screen") {
            Toggle("Enable splash screen", isOn: $splashEnabled)
                .disabled(splashAssetBusy)
                .accessibilityIdentifier("admin.branding.splash.enabled")
            Button("Save Splash Screen Setting") { save(.splash(enabled: splashEnabled), notice: "Splash Screen Setting Saved") }
                .disabled(!splashEdited || splashAssetBusy)
                .accessibilityIdentifier("admin.branding.splash.save")
            if original?.splashEnabled == true {
                AdministrationBrandingSplashEditor(client: client, isCurrent: isCurrent, busy: $splashAssetBusy)
                    .disabled(splashEdited)
            }
        }
        .disabled(task != nil)
    }

    @ViewBuilder private func editor(_ field: Field, _ title: LocalizedStringResource, text: Binding<String>) -> some View {
        let identifier = field == .disclaimer ? "admin.branding.disclaimer" : "admin.branding.css"
        #if os(tvOS)
        TextField(text: text) { Text(title) }
            .accessibilityIdentifier(identifier)
        #else
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
            TextEditor(text: text)
                .frame(minHeight: 96)
                .font(field == .customCSS ? .body.monospaced() : .body)
                .textInputAutocapitalization(field == .customCSS ? .never : .sentences)
                .autocorrectionDisabled(field == .customCSS)
                .focused($focusedField, equals: field)
                .accessibilityLabel(Text(title))
                .accessibilityIdentifier(identifier)
        }
        #endif
    }

    private func errorSection(_ issue: Issue) -> some View {
        Section {
            Label { Text(issue.title) } icon: { Image(systemName: issue == .permission ? "lock" : "exclamationmark.circle") }
            if original == nil {
                Button("Retry", action: reload)
            } else if issue == .changed {
                Button("Reload Branding") { discardAction = .reload }
            }
        }
    }

    private func reload() {
        discardAction = nil
        original = nil
        issue = nil
        notice = nil
        revision += 1
    }

    private func load() async {
        guard original == nil, isCurrent() else { return }
        do {
            let configuration = try await client.brandingConfiguration(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            apply(configuration, keeping: [])
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent(), !Task.isCancelled else { return }
            issue = Issue(error, saving: false)
        }
    }

    private func save(_ edits: AdministrationBrandingEdits, notice: LocalizedStringResource) {
        guard task == nil, !splashAssetBusy, let original, isCurrent(), !edits.changes.isEmpty else { return }
        var pending = Set(webEdits.changes.keys)
        if splashEdited { pending.insert(.splash) }
        let remaining = pending.subtracting(edits.changes.keys)
        focusedField = nil
        self.notice = nil
        issue = nil
        task = Task {
            defer { task = nil }
            do {
                let configuration = try await client.saveBranding(edits, from: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                apply(configuration, keeping: remaining)
                self.notice = notice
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

    private func apply(_ configuration: AdministrationBrandingConfiguration, keeping pending: Set<Field>) {
        var baseline = configuration
        for field in pending { baseline.fields[field] = original?.fields[field] }
        original = baseline
        if !pending.contains(.disclaimer) { disclaimer = configuration.disclaimer }
        if !pending.contains(.customCSS) { customCSS = configuration.customCSS }
        if !pending.contains(.splash) { splashEnabled = configuration.splashEnabled }
    }
}
