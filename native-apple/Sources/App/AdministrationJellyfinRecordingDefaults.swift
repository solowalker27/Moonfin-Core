import Foundation
import SwiftUI

enum AdministrationJellyfinRecordingField: String, CaseIterable, Sendable {
    case guideDays = "GuideDays"
    case wakeServer = "WakeServer"
    case prePadding = "PrePaddingSeconds"
    case postPadding = "PostPaddingSeconds"

    static let guideDaysRange = 1...14

    fileprivate func accepts(_ edit: AdministrationConfigurationEdit) -> Bool {
        switch (self, edit) {
        case (.guideDays, .null), (.wakeServer, .bool):
            true
        case (.guideDays, .integer(let days)):
            Self.guideDaysRange.contains(days)
        case (.prePadding, .integer(let seconds)), (.postPadding, .integer(let seconds)):
            (0...Int(Int32.max)).contains(seconds)
        default:
            false
        }
    }
}

struct AdministrationJellyfinRecordingConfiguration: Sendable {
    fileprivate let accountID: String
    fileprivate let baseline: [AdministrationJellyfinRecordingField: Data]

    fileprivate init(accountID: String, values: [String: Any]) throws {
        self.accountID = accountID
        baseline = try AdministrationConfigurationDocument.fragments(AdministrationJellyfinRecordingField.allCases, in: values)
    }

    var guideDays: Int? { value(.guideDays) }
    var wakeServer: Bool? {
        if baseline[.wakeServer] == Data("null".utf8) { return true }
        return value(.wakeServer)
    }

    func paddingSeconds(_ field: AdministrationJellyfinRecordingField) -> Int {
        value(field) ?? 0
    }

    private func value<T: Decodable>(_ field: AdministrationJellyfinRecordingField) -> T? {
        guard let fragment = baseline[field] else { return nil }
        return try? JSONDecoder().decode(T.self, from: fragment)
    }
}

private enum AdministrationJellyfinRecordingInputError: Error {
    case invalidMinutes
}

struct AdministrationJellyfinRecordingDraft {
    private typealias Field = AdministrationJellyfinRecordingField

    var guideDays: Int?
    var wakeServer: Bool
    var prePaddingMinutes: String
    var postPaddingMinutes: String

    init(configuration: AdministrationJellyfinRecordingConfiguration? = nil, locale: Locale = .current) {
        guideDays = configuration?.guideDays
        wakeServer = configuration?.wakeServer ?? false
        prePaddingMinutes = Self.displayMinutes(configuration?.paddingSeconds(.prePadding) ?? 0, locale: locale)
        postPaddingMinutes = Self.displayMinutes(configuration?.paddingSeconds(.postPadding) ?? 0, locale: locale)
    }

    func edits(from configuration: AdministrationJellyfinRecordingConfiguration, locale: Locale = .current)
        throws -> [AdministrationJellyfinRecordingField: AdministrationConfigurationEdit] {
        var changes: [Field: AdministrationConfigurationEdit] = [:]
        if guideDays != configuration.guideDays {
            changes[.guideDays] = guideDays.map(AdministrationConfigurationEdit.integer) ?? .null
        }
        if let previous = configuration.wakeServer, wakeServer != previous {
            changes[.wakeServer] = .bool(wakeServer)
        }
        for (field, minutes) in [(Field.prePadding, prePaddingMinutes), (.postPadding, postPaddingMinutes)] {
            let previous = configuration.paddingSeconds(field)
            guard minutes != Self.displayMinutes(previous, locale: locale) else { continue }
            guard let seconds = Self.parseMinutes(minutes, locale: locale) else {
                throw AdministrationJellyfinRecordingInputError.invalidMinutes
            }
            if seconds != previous { changes[field] = .integer(seconds) }
        }
        return changes
    }

    private static func displayMinutes(_ seconds: Int, locale: Locale) -> String {
        let minutes = NSDecimalNumber(decimal: Decimal(seconds) / 60).stringValue
        return minutes.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    private static func parseMinutes(_ minutes: String, locale: Locale) -> Int? {
        let text = minutes.trimmingCharacters(in: .whitespacesAndNewlines)
        let separator = locale.decimalSeparator ?? "."
        guard separator == "." || !text.contains(".") else { return nil }
        let normalized = text.replacingOccurrences(of: separator, with: ".")
        guard normalized.utf8.count <= 64,
              normalized.range(of: #"^(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#, options: .regularExpression) != nil,
              let decimal = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var unrounded = decimal * 60
        var seconds = Decimal.zero
        NSDecimalRound(&seconds, &unrounded, 0, .plain)
        guard !seconds.isNaN, seconds <= Decimal(Int32.max) else { return nil }
        return NSDecimalNumber(decimal: seconds).intValue
    }
}

extension ServerAdministrationClient {
    private static let jellyfinRecordingDefaultsPath = ["System", "Configuration", "livetv"]

    func jellyfinRecordingDefaults(isCurrent: @escaping CurrentScope = { true }) async throws
        -> AdministrationJellyfinRecordingConfiguration {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        let values = try await readAdministrationConfiguration(Self.jellyfinRecordingDefaultsPath, isCurrent: isCurrent)
        return try AdministrationJellyfinRecordingConfiguration(accountID: currentAccountID, values: values)
    }

    func saveJellyfinRecordingDefaults(_ edits: [AdministrationJellyfinRecordingField: AdministrationConfigurationEdit],
                                       from previous: AdministrationJellyfinRecordingConfiguration,
                                       isCurrent: @escaping CurrentScope = { true }) async throws
        -> AdministrationJellyfinRecordingConfiguration {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        guard edits.allSatisfy({ $0.key.accepts($0.value) }),
              edits[.wakeServer] == nil || previous.wakeServer != nil else { throw AdministrationConfigurationError.unsupported }
        guard !edits.isEmpty else { return previous }
        var values = try await readAdministrationConfiguration(Self.jellyfinRecordingDefaultsPath, isCurrent: isCurrent)
        if edits[.wakeServer] != nil {
            let current = try AdministrationJellyfinRecordingConfiguration(accountID: currentAccountID, values: values)
            guard current.wakeServer != nil else { throw AdministrationConfigurationError.changed }
        }
        if try AdministrationConfigurationDocument.merge(edits, baseline: previous.baseline, into: &values) {
            try await postAdministrationConfiguration(values, to: Self.jellyfinRecordingDefaultsPath, isCurrent: isCurrent)
        }
        return try AdministrationJellyfinRecordingConfiguration(accountID: currentAccountID, values: values)
    }
}

struct AdministrationJellyfinRecordingDefaultsView: View {
    private typealias Field = AdministrationJellyfinRecordingField

    private enum Issue: Equatable {
        case permission
        case changed
        case loadFailed
        case saveFailed

        var message: LocalizedStringResource {
            switch self {
            case .permission: "Administrator Access Required"
            case .changed: "Recording Settings Changed on the Server"
            case .loadFailed: "Couldn’t Load Recording Settings"
            case .saveFailed: "Couldn’t Save Recording Settings"
            }
        }
    }

    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope
    @Environment(\.locale) private var locale
    @State private var original: AdministrationJellyfinRecordingConfiguration?
    @State private var draft = AdministrationJellyfinRecordingDraft()
    @State private var issue: Issue?
    @State private var revision = 0
    @State private var saving: Task<Void, Never>?
    @State private var saved = false

    private var edits: [Field: AdministrationConfigurationEdit]? {
        guard let original else { return nil }
        return try? draft.edits(from: original, locale: locale)
    }

    private var canSave: Bool {
        isCurrent() && saving == nil && issue != .permission && issue != .changed && edits?.isEmpty == false
    }

    var body: some View {
        Form {
            if !isCurrent() || issue == .permission {
                Label("Administrator Access Required", systemImage: "lock")
            } else {
                if let issue {
                    Section {
                        Label { Text(issue.message) } icon: { Image(systemName: "exclamationmark.circle") }
                        if issue == .loadFailed || issue == .changed {
                            Button("Reload Recording Settings", action: reload)
                        }
                    }
                }
                if let original {
                    fields(original)
                        .disabled(saving != nil || issue == .changed)
                    if saved && edits?.isEmpty == true {
                        Label("Recording Settings Saved", systemImage: "checkmark.circle")
                    }
                } else if issue == nil {
                    ProgressView("Loading Settings…")
                }
            }
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .navigationTitle("Recording Settings")
        .toolbar {
            if original != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!canSave)
                        .accessibilityIdentifier("admin.livetv.recordingDefaults.save")
                }
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { saving?.cancel() }
    }

    @ViewBuilder
    private func fields(_ original: AdministrationJellyfinRecordingConfiguration) -> some View {
        Section("Guide data") {
            Picker("Number of days of guide data to download", selection: $draft.guideDays) {
                Text("Automatic").tag(Optional<Int>.none)
                ForEach(Field.guideDaysRange, id: \.self) { days in
                    Text("\(days) days").tag(Optional(days))
                }
                if let legacy = original.guideDays, !Field.guideDaysRange.contains(legacy) {
                    Text("\(legacy) days").tag(Optional(legacy))
                }
            }
            #if os(iOS)
            .pickerStyle(.menu)
            #endif
            .accessibilityIdentifier("admin.livetv.recordingDefaults.field.GuideDays")
            .accessibilityValue(draft.guideDays.map { Text("\($0) days") } ?? Text("Automatic"))
            if original.wakeServer != nil {
                Toggle("Wake the server for recordings", isOn: $draft.wakeServer)
                    .accessibilityIdentifier("admin.livetv.recordingDefaults.field.WakeServer")
            }
        }
        Section("Default recording settings") {
            paddingField(LocalizedStringResource("Start when possible"), unit: LocalizedStringResource("minutes before"),
                         minutes: $draft.prePaddingMinutes, field: .prePadding)
            paddingField(LocalizedStringResource("Stop when possible"), unit: LocalizedStringResource("minutes after"),
                         minutes: $draft.postPaddingMinutes, field: .postPadding)
            if edits == nil {
                Text("Enter a nonnegative number of minutes for recording padding.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func paddingField(_ title: LocalizedStringResource, unit: LocalizedStringResource,
                              minutes: Binding<String>, field: Field) -> some View {
        LabeledContent {
            HStack {
                TextField(text: minutes) { Text(title) }
                    .multilineTextAlignment(.trailing)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                    .accessibilityIdentifier("admin.livetv.recordingDefaults.field.\(field.rawValue)")
                Text(unit).foregroundStyle(.secondary)
            }
        } label: {
            Text(title)
        }
    }

    private func load() async {
        do {
            let configuration = try await client.jellyfinRecordingDefaults(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            present(configuration)
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            issue = administrationLiveTVAccessDenied(error) ? .permission : .loadFailed
        }
    }

    private func save() {
        guard canSave, let original, let edits else { return }
        saved = false
        issue = nil
        saving = Task {
            defer { saving = nil }
            do {
                let configuration = try await client.saveJellyfinRecordingDefaults(edits, from: original, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                present(configuration)
                saved = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    self.original = nil
                    draft = AdministrationJellyfinRecordingDraft()
                    issue = .permission
                } else if case AdministrationConfigurationError.changed = error {
                    issue = .changed
                } else {
                    issue = .saveFailed
                }
            }
        }
    }

    private func present(_ configuration: AdministrationJellyfinRecordingConfiguration) {
        original = configuration
        draft = AdministrationJellyfinRecordingDraft(configuration: configuration, locale: locale)
    }

    private func reload() {
        original = nil
        draft = AdministrationJellyfinRecordingDraft()
        issue = nil
        saved = false
        revision += 1
    }

}
