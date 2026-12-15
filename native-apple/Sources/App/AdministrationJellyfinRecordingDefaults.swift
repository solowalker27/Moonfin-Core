import Foundation
import SwiftUI

enum AdministrationRecordingField: String, CaseIterable, Identifiable, Sendable {
    case guideDays = "GuideDays"
    case wakeServer = "WakeServer"
    case prePadding = "PrePaddingSeconds"
    case postPadding = "PostPaddingSeconds"
    case recordingPath = "RecordingPath"
    case movieRecordingPath = "MovieRecordingPath"
    case seriesRecordingPath = "SeriesRecordingPath"

    static let guideDaysRange = 1...14
    static let directoryFields: [Self] = [.recordingPath, .movieRecordingPath, .seriesRecordingPath]
    var id: Self { self }

    fileprivate var directoryTitle: LocalizedStringResource {
        switch self {
        case .movieRecordingPath: LocalizedStringResource("Movie recording path")
        case .seriesRecordingPath: LocalizedStringResource("Series recording path")
        default: LocalizedStringResource("Default recording path")
        }
    }

    fileprivate func accepts(_ edit: AdministrationConfigurationEdit) -> Bool {
        switch (self, edit) {
        case (.guideDays, .null), (.wakeServer, .bool):
            true
        case (.guideDays, .integer(let days)):
            Self.guideDaysRange.contains(days)
        case (.prePadding, .integer(let seconds)), (.postPadding, .integer(let seconds)):
            (0...Int(Int32.max)).contains(seconds)
        case (.recordingPath, .string), (.movieRecordingPath, .string), (.seriesRecordingPath, .string):
            true
        default:
            false
        }
    }
}

struct AdministrationRecordingConfiguration: Sendable {
    fileprivate let provider: ServerKind
    fileprivate let accountID: String
    fileprivate let baseline: [AdministrationRecordingField: Data]

    fileprivate init(provider: ServerKind, accountID: String, values: [String: Any]) throws {
        self.provider = provider
        self.accountID = accountID
        baseline = try AdministrationConfigurationDocument.fragments(AdministrationRecordingField.allCases, in: values)
    }

    var guideDays: Int? { value(.guideDays) }
    var wakeServer: Bool? {
        if baseline[.wakeServer] == Data("null".utf8) { return true }
        return value(.wakeServer)
    }

    func paddingSeconds(_ field: AdministrationRecordingField) -> Int {
        value(field) ?? 0
    }

    func directory(_ field: AdministrationRecordingField) -> String {
        value(field) ?? ""
    }

    private func value<T: Decodable>(_ field: AdministrationRecordingField) -> T? {
        guard let fragment = baseline[field] else { return nil }
        return try? JSONDecoder().decode(T.self, from: fragment)
    }
}

private enum AdministrationRecordingInputError: Error {
    case invalidMinutes
}

struct AdministrationRecordingDraft {
    private typealias Field = AdministrationRecordingField

    var guideDays: Int?
    var wakeServer: Bool
    var prePaddingMinutes: String
    var postPaddingMinutes: String
    var directories: [AdministrationRecordingField: String]

    init(configuration: AdministrationRecordingConfiguration? = nil, locale: Locale = .current) {
        guideDays = configuration?.guideDays
        wakeServer = configuration?.wakeServer ?? false
        prePaddingMinutes = Self.displayMinutes(configuration?.paddingSeconds(.prePadding) ?? 0, locale: locale)
        postPaddingMinutes = Self.displayMinutes(configuration?.paddingSeconds(.postPadding) ?? 0, locale: locale)
        directories = Dictionary(uniqueKeysWithValues: Field.directoryFields.map { ($0, configuration?.directory($0) ?? "") })
    }

    func edits(from configuration: AdministrationRecordingConfiguration, locale: Locale = .current)
        throws -> [AdministrationRecordingField: AdministrationConfigurationEdit] {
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
                throw AdministrationRecordingInputError.invalidMinutes
            }
            if seconds != previous { changes[field] = .integer(seconds) }
        }
        for field in Field.directoryFields {
            let previous = configuration.directory(field)
            let proposed = directories[field, default: ""]
            guard proposed != previous else { continue }
            let path = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
            if path != previous { changes[field] = .string(path) }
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
    private static let recordingDefaultsPath = ["System", "Configuration", "livetv"]

    func jellyfinRecordingDefaults(isCurrent: @escaping CurrentScope = { true }) async throws
        -> AdministrationRecordingConfiguration {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        let values = try await readAdministrationConfiguration(Self.recordingDefaultsPath, isCurrent: isCurrent)
        return try AdministrationRecordingConfiguration(provider: .jellyfin, accountID: currentAccountID, values: values)
    }

    func saveJellyfinRecordingDefaults(_ edits: [AdministrationRecordingField: AdministrationConfigurationEdit],
                                       from previous: AdministrationRecordingConfiguration,
                                       isCurrent: @escaping CurrentScope = { true }) async throws
        -> AdministrationRecordingConfiguration {
        guard providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard previous.provider == .jellyfin, previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent()
        else { throw CancellationError() }
        guard edits.allSatisfy({ $0.key.accepts($0.value) }),
              edits[.wakeServer] == nil || previous.wakeServer != nil else { throw AdministrationConfigurationError.unsupported }
        guard !edits.isEmpty else { return previous }
        for field in AdministrationRecordingField.directoryFields {
            if case .string(let path)? = edits[field], !path.isEmpty {
                try await validateJellyfinWritableFolder(path, isCurrent: isCurrent)
            }
        }
        var values = try await readAdministrationConfiguration(Self.recordingDefaultsPath, isCurrent: isCurrent)
        if edits[.wakeServer] != nil {
            let current = try AdministrationRecordingConfiguration(provider: .jellyfin, accountID: currentAccountID, values: values)
            guard current.wakeServer != nil else { throw AdministrationConfigurationError.changed }
        }
        if try AdministrationConfigurationDocument.merge(edits, baseline: previous.baseline, into: &values) {
            try await postAdministrationConfiguration(values, to: Self.recordingDefaultsPath, isCurrent: isCurrent)
        }
        return try AdministrationRecordingConfiguration(provider: .jellyfin, accountID: currentAccountID, values: values)
    }

    func embyRecordingDefaults(isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationRecordingConfiguration {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        let values = try await readAdministrationConfiguration(Self.recordingDefaultsPath, isCurrent: isCurrent, cacheControl: "no-store")
        return try AdministrationRecordingConfiguration(provider: .emby, accountID: currentAccountID, values: values)
    }

    func saveEmbyRecordingDefaults(_ edits: [AdministrationRecordingField: AdministrationConfigurationEdit],
                                    from previous: AdministrationRecordingConfiguration,
                                    isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationRecordingConfiguration {
        guard providerKind == .emby else { throw AdministrationConfigurationError.unsupported }
        guard previous.provider == .emby, previous.accountID == currentAccountID, !Task.isCancelled, await isCurrent()
        else { throw CancellationError() }
        guard edits.allSatisfy({ !AdministrationRecordingField.directoryFields.contains($0.key) && $0.key.accepts($0.value) }),
              edits[.wakeServer] == nil || previous.wakeServer != nil else { throw AdministrationConfigurationError.unsupported }
        guard !edits.isEmpty else { return previous }

        var values = try await readAdministrationConfiguration(Self.recordingDefaultsPath, isCurrent: isCurrent, cacheControl: "no-store")
        let current = try AdministrationRecordingConfiguration(provider: .emby, accountID: currentAccountID, values: values)
        if edits[.wakeServer] != nil, current.wakeServer == nil { throw AdministrationConfigurationError.changed }
        guard try AdministrationConfigurationDocument.merge(edits, baseline: previous.baseline, into: &values) else { return current }

        try await postAdministrationConfiguration(values, to: Self.recordingDefaultsPath, isCurrent: isCurrent, cacheControl: "no-store")
        let confirmed = try await embyRecordingDefaults(isCurrent: isCurrent)
        let updatedFields = Array(edits.keys)
        var expected = try AdministrationConfigurationDocument.fragments(updatedFields, in: values)
        // Stock Emby omits GuideDays when Automatic is selected.
        if case .null? = edits[.guideDays], confirmed.baseline[.guideDays] == nil {
            expected[.guideDays] = nil
        }
        guard updatedFields.allSatisfy({ expected[$0] == confirmed.baseline[$0] }) else { throw AdministrationConfigurationError.changed }
        return confirmed
    }
}

struct AdministrationRecordingDefaultsView: View {
    private typealias Field = AdministrationRecordingField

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
    @State private var original: AdministrationRecordingConfiguration?
    @State private var draft = AdministrationRecordingDraft()
    @State private var issue: Issue?
    @State private var revision = 0
    @State private var saving: Task<Void, Never>?
    @State private var saved = false
    @State private var browsingFolder: Field?

    private var accessibilityPrefix: String {
        client.isEmby ? "admin.emby.livetv.recordingDefaults" : "admin.livetv.recordingDefaults"
    }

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
                    if !client.isEmby {
                        directories.disabled(saving != nil || issue == .changed)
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
                        .accessibilityIdentifier("\(accessibilityPrefix).save")
                }
            }
        }
        .sheet(item: $browsingFolder) { field in
            if !client.isEmby, isCurrent() {
                let path = draft.directories[field, default: ""]
                AdministrationServerPathPicker(client: client, path: path.isEmpty ? nil : path,
                                               selection: .jellyfinWritableFolder, isCurrent: isCurrent) { selected in
                    guard browsingFolder == field, isCurrent() else { return }
                    draft.directories[field] = selected
                    browsingFolder = nil
                }
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { saving?.cancel() }
    }

    @ViewBuilder
    private func fields(_ original: AdministrationRecordingConfiguration) -> some View {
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
            .accessibilityIdentifier("\(accessibilityPrefix).field.GuideDays")
            .accessibilityValue(draft.guideDays.map { Text("\($0) days") } ?? Text("Automatic"))
            if original.wakeServer != nil {
                Toggle("Wake the server for recordings", isOn: $draft.wakeServer)
                    .accessibilityIdentifier("\(accessibilityPrefix).field.WakeServer")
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
                    .accessibilityIdentifier("\(accessibilityPrefix).field.\(field.rawValue)")
                Text(unit).foregroundStyle(.secondary)
            }
        } label: {
            Text(title)
        }
    }

    private var directories: some View {
        Section {
            ForEach(Field.directoryFields) { field in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(field.directoryTitle).font(.subheadline)
                        TextField(text: Binding(get: { draft.directories[field, default: ""] },
                                                set: { draft.directories[field] = $0 })) {
                            Text("Default")
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel(Text(field.directoryTitle))
                        .accessibilityIdentifier("\(accessibilityPrefix).field.\(field.rawValue)")
                    }
                    Button {
                        guard isCurrent() else { return }
                        browsingFolder = field
                    } label: {
                        Label { Text("Browse \(Text(field.directoryTitle))") } icon: { Image(systemName: "folder") }
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("\(accessibilityPrefix).browse.\(field.rawValue)")
                }
            }
        } header: {
            Text("Recording paths")
        } footer: {
            Text("Where recordings are saved. If empty, the server's program data folder is used.")
        }
    }

    private func load() async {
        do {
            let configuration = if client.isEmby {
                try await client.embyRecordingDefaults(isCurrent: isCurrent)
            } else {
                try await client.jellyfinRecordingDefaults(isCurrent: isCurrent)
            }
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
                let configuration = if client.isEmby {
                    try await client.saveEmbyRecordingDefaults(edits, from: original, isCurrent: isCurrent)
                } else {
                    try await client.saveJellyfinRecordingDefaults(edits, from: original, isCurrent: isCurrent)
                }
                guard !Task.isCancelled, isCurrent() else { return }
                present(configuration)
                saved = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                if administrationLiveTVAccessDenied(error) {
                    self.original = nil
                    draft = AdministrationRecordingDraft()
                    issue = .permission
                } else if case AdministrationConfigurationError.changed = error {
                    issue = .changed
                } else {
                    issue = .saveFailed
                }
            }
        }
    }

    private func present(_ configuration: AdministrationRecordingConfiguration) {
        original = configuration
        draft = AdministrationRecordingDraft(configuration: configuration, locale: locale)
    }

    private func reload() {
        original = nil
        draft = AdministrationRecordingDraft()
        issue = nil
        saved = false
        revision += 1
    }

}
