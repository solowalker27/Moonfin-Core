import Foundation
import SwiftUI

enum AdministrationEncodingProvider: Equatable, Sendable {
    case jellyfin, emby

    init?(_ provider: ServerKind) {
        switch provider {
        case .jellyfin: self = .jellyfin
        case .emby: self = .emby
        default: return nil
        }
    }

    fileprivate var fields: [AdministrationEncodingField] {
        switch self {
        case .jellyfin: [.hevc, .av1, .preset, .h265, .h264, .threads, .deinterlace, .doubleRate]
        case .emby: [.throttle, .downmixBoost, .subtitleExtraction, .fontExtraction, .embyHevc, .maximumWidth]
        }
    }

    var accessibilityPrefix: String {
        self == .jellyfin ? "admin.encoding" : "admin.emby.encoding"
    }
}

enum AdministrationEncodingField: String, Sendable {
    case hevc = "AllowHevcEncoding"
    case av1 = "AllowAv1Encoding"
    case preset = "EncoderPreset"
    case h265 = "H265Crf"
    case h264 = "H264Crf"
    case threads = "EncodingThreadCount"
    case deinterlace = "DeinterlaceMethod"
    case doubleRate = "DeinterlaceDoubleRate"
    case throttle = "EnableThrottling"
    case downmixBoost = "DownMixAudioBoost"
    case subtitleExtraction = "EnableSubtitleExtraction"
    case fontExtraction = "EnableOnTheFlyAttachmentExtraction"
    case embyHevc = "EnableHevcEncoding"
    case maximumWidth = "TranscodingMaxWidth"

    private static let presets = ["auto", "veryslow", "slower", "slow", "medium", "fast",
                                  "faster", "veryfast", "superfast", "ultrafast"]
    private static let threadCounts = [-1] + Array(1...16) + [0]
    private static let deinterlacers = ["yadif", "bwdif"]
    private static let crfRange = 0...51
    private static let downmixRange = 0.5...3.0
    private static let widths = [0, 3840, 1920, 1280, 720]

    fileprivate var choices: [String] {
        switch self {
        case .preset: Self.presets
        case .threads: Self.threadCounts.map(String.init)
        case .deinterlace: Self.deinterlacers
        case .maximumWidth: Self.widths.map(String.init)
        default: []
        }
    }

    var suggestedNumber: Int {
        switch self {
        case .h265: 28
        case .downmixBoost: 1
        default: 23
        }
    }

    func clampedNumber(_ text: String) -> Int {
        let parsed = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        let number = parsed.flatMap { $0.isFinite ? $0 : nil } ?? Double(suggestedNumber)
        return Int(min(max(number, Double(Self.crfRange.lowerBound)), Double(Self.crfRange.upperBound)))
    }

    static func clampedDownmix(_ text: String, decimalSeparator: String = Locale.current.decimalSeparator ?? ".") -> Double {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: decimalSeparator, with: ".")
        let parsed = Double(normalized)
        let number = parsed.flatMap { $0.isFinite ? $0 : nil } ?? Double(Self.downmixBoost.suggestedNumber)
        return min(max(number, Self.downmixRange.lowerBound), Self.downmixRange.upperBound)
    }

    fileprivate var isSwitch: Bool {
        switch self {
        case .hevc, .av1, .doubleRate, .throttle, .subtitleExtraction, .fontExtraction, .embyHevc: true
        default: false
        }
    }

    fileprivate func accepts(_ edit: AdministrationConfigurationEdit) -> Bool {
        switch (self, edit) {
        case (_, .bool): isSwitch
        case (.preset, .string(let text)): Self.presets.contains(text)
        case (.deinterlace, .string(let text)): Self.deinterlacers.contains(text)
        case (.threads, .integer(let count)): Self.threadCounts.contains(count)
        case (.maximumWidth, .integer(let width)): Self.widths.contains(width)
        case (.downmixBoost, .decimal(let number)): number.isFinite && Self.downmixRange.contains(number)
        case (.h264, .integer(let number)), (.h265, .integer(let number)): Self.crfRange.contains(number)
        default: false
        }
    }

    fileprivate func edit(for text: String) -> AdministrationConfigurationEdit? {
        switch self {
        case .hevc, .av1, .doubleRate, .throttle, .subtitleExtraction, .fontExtraction, .embyHevc: .bool(text == "true")
        case .h264, .h265: .integer(clampedNumber(text))
        case .threads, .maximumWidth: Int(text).map(AdministrationConfigurationEdit.integer)
        case .downmixBoost: .decimal(Self.clampedDownmix(text))
        case .preset, .deinterlace: .string(text)
        }
    }
}

struct AdministrationEncodingConfiguration: Sendable {
    fileprivate let accountID: String
    fileprivate let provider: AdministrationEncodingProvider
    fileprivate let baseline: [AdministrationEncodingField: Data]

    init(accountID: String, values: [String: Any], provider: AdministrationEncodingProvider = .jellyfin) throws {
        self.accountID = accountID
        self.provider = provider
        baseline = try AdministrationConfigurationDocument.fragments(provider.fields, in: values)
    }

    func text(_ field: AdministrationEncodingField) -> String {
        let decoder = JSONDecoder()
        if field == .maximumWidth {
            guard let data = baseline[field] else { return "0" }
            if let width = try? decoder.decode(Int.self, from: data) { return String(width) }
            let number = try? decoder.decode(Double.self, from: data)
            return String(number.flatMap { Int(exactly: $0.rounded(.towardZero)) } ?? 0)
        }
        guard let data = baseline[field] else { return field.isSwitch ? "false" : "" }
        if field.isSwitch {
            return String((try? decoder.decode(Bool.self, from: data)) ?? false)
        }
        if let text = try? decoder.decode(String.self, from: data) { return text }
        if let number = try? decoder.decode(Int.self, from: data) { return String(number) }
        if let number = try? decoder.decode(Double.self, from: data) { return String(number) }
        return ""
    }
}

extension ServerAdministrationClient {
    private static let encodingPath = ["System", "Configuration", "encoding"]

    func encodingConfiguration(for provider: AdministrationEncodingProvider = .jellyfin,
                               isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEncodingConfiguration {
        guard AdministrationEncodingProvider(providerKind) == provider else { throw AdministrationConfigurationError.unsupported }
        let values = try await readAdministrationConfiguration(Self.encodingPath, isCurrent: isCurrent)
        return try AdministrationEncodingConfiguration(accountID: currentAccountID, values: values, provider: provider)
    }

    func saveEncodingConfiguration(_ edits: [AdministrationEncodingField: AdministrationConfigurationEdit],
                                   from original: AdministrationEncodingConfiguration,
                                   for provider: AdministrationEncodingProvider = .jellyfin,
                                   isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationEncodingConfiguration {
        guard AdministrationEncodingProvider(providerKind) == provider else { throw AdministrationConfigurationError.unsupported }
        guard original.provider == provider, original.accountID == currentAccountID,
              !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        guard edits.allSatisfy({ provider.fields.contains($0.key) && $0.key.accepts($0.value) }) else {
            throw AdministrationConfigurationError.unsupported
        }
        guard !edits.isEmpty else { return original }
        var values = try await readAdministrationConfiguration(Self.encodingPath, isCurrent: isCurrent)
        if try AdministrationConfigurationDocument.merge(edits, baseline: original.baseline, into: &values) {
            try await postAdministrationConfiguration(values, to: Self.encodingPath, isCurrent: isCurrent)
        }
        return try AdministrationEncodingConfiguration(accountID: currentAccountID, values: values, provider: provider)
    }
}

struct AdministrationEncodingSettingsView: View {
    private typealias Field = AdministrationEncodingField

    private enum Issue {
        case permission, changed, load, save

        init(_ error: any Error, saving: Bool) {
            if case MediaServerError.http(let status) = error, status == 401 || status == 403 { self = .permission }
            else if case AdministrationConfigurationError.changed = error { self = .changed }
            else { self = saving ? .save : .load }
        }

        var title: LocalizedStringResource {
            switch self {
            case .permission: LocalizedStringResource("Administrator Access Required")
            case .changed: LocalizedStringResource("Transcoding Settings Changed on the Server")
            case .load: LocalizedStringResource("Could not load transcoding settings")
            case .save: LocalizedStringResource("Couldn’t Save Transcoding Settings")
            }
        }
    }

    private enum DiscardAction { case back, revert, reload }

    let client: ServerAdministrationClient
    let provider: AdministrationEncodingProvider
    let isCurrent: ServerAdministrationClient.CurrentScope

    @Environment(\.dismiss) private var dismiss
    @State private var original: AdministrationEncodingConfiguration?
    @State private var draft: [Field: String] = [:]
    @State private var issue: Issue?
    @State private var saved = false
    @State private var saving: Task<Void, Never>?
    @State private var revision = 0
    @State private var discard: DiscardAction?

    private var edits: [Field: AdministrationConfigurationEdit] {
        guard let original else { return [:] }
        return draft.reduce(into: [:]) { edits, entry in
            if entry.value != original.text(entry.key), let edit = entry.key.edit(for: entry.value) {
                edits[entry.key] = edit
            }
        }
    }

    var body: some View {
        Form {
            if isCurrent() {
                if let issue {
                    Section {
                        Label { Text(issue.title) } icon: { Image(systemName: issue == .permission ? "lock" : "exclamationmark.circle") }
                        if original == nil {
                            Button("Retry", action: reload)
                        } else if issue == .changed {
                            Button("Reload Settings") { discard = .reload }
                        }
                    }
                }
                if saved && edits.isEmpty { Label("Transcoding Settings Saved", systemImage: "checkmark.circle") }
                if original != nil {
                    Group {
                        switch provider {
                        case .jellyfin:
                            Section("Encoding") { jellyfinControls }
                        case .emby:
                            Section { embyControls }
                        }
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
        .navigationTitle("Transcoding")
        .navigationBarBackButtonHidden(!edits.isEmpty)
        .toolbar {
            if original != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(edits.isEmpty || saving != nil || !isCurrent())
                        .accessibilityIdentifier("\(provider.accessibilityPrefix).save")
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
        .confirmationDialog("Discard Transcoding Settings Changes?", isPresented: Binding(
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

    @ViewBuilder private var jellyfinControls: some View {
        toggle(.hevc, LocalizedStringResource("Allow HEVC encoding"))
        toggle(.av1, LocalizedStringResource("Allow AV1 encoding"))
        selection(.preset, LocalizedStringResource("Encoder preset"))
        number(.h265, LocalizedStringResource("H.265 (HEVC) encoding CRF"))
        number(.h264, LocalizedStringResource("H.264 encoding CRF"))
        withHelp(LocalizedStringResource("The most threads a transcode can use. Fewer threads lower CPU use but may be too slow for smooth playback.")) {
            selection(.threads, LocalizedStringResource("Encoding threads"))
        }
        selection(.deinterlace, LocalizedStringResource("Deinterlace method"))
        toggle(.doubleRate, LocalizedStringResource("Double the frame rate when deinterlacing"))
    }

    @ViewBuilder private var embyControls: some View {
        withHelp(LocalizedStringResource("Slows transcoding down once enough is buffered, to lower CPU use.")) {
            toggle(.throttle, LocalizedStringResource("Throttle buffering"))
        }
        withHelp(LocalizedStringResource("Raises the volume when audio is downmixed. 1 keeps the original volume.")) {
            number(.downmixBoost, LocalizedStringResource("Audio downmix boost"))
        }
        toggle(.subtitleExtraction, LocalizedStringResource("Allow subtitle extraction on the fly"))
        toggle(.fontExtraction, LocalizedStringResource("Allow font extraction on the fly"))
        toggle(.embyHevc, LocalizedStringResource("Allow HEVC encoding"))
        withHelp(LocalizedStringResource("A limit on every transcode, whatever quality the app asks for.")) {
            selection(.maximumWidth, LocalizedStringResource("Max transcoding resolution"))
        }
    }

    private func withHelp<Control: View>(_ help: LocalizedStringResource, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            control()
            Text(help).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func identifier(_ field: Field) -> String { "\(provider.accessibilityPrefix).field.\(field.rawValue)" }

    private func toggle(_ field: Field, _ title: LocalizedStringResource) -> some View {
        Toggle(isOn: Binding(get: { draft[field] == "true" }, set: { draft[field] = String($0) })) {
            Text(title)
        }
        .accessibilityIdentifier(identifier(field))
    }

    private func number(_ field: Field, _ title: LocalizedStringResource) -> some View {
        TextField(text: binding(field), prompt: Text(verbatim: String(field.suggestedNumber))) {
            Text(title)
        }
        #if os(iOS)
        .keyboardType(field == .downmixBoost ? .decimalPad : .numberPad)
        #endif
        .accessibilityIdentifier(identifier(field))
    }

    private func selection(_ field: Field, _ title: LocalizedStringResource) -> some View {
        let current = draft[field, default: ""]
        return Picker(selection: binding(field)) {
            ForEach(field.choices, id: \.self) { choice in
                choiceCaption(field, choice).tag(choice)
            }
            if !field.choices.contains(current) {
                if current.isEmpty {
                    Text("Select").tag(current).disabled(true)
                } else {
                    Text(verbatim: current).tag(current)
                }
            }
        } label: {
            Text(title)
        }
        #if os(iOS)
        .pickerStyle(.menu)
        #endif
        .accessibilityIdentifier(identifier(field))
    }

    @ViewBuilder private func choiceCaption(_ field: Field, _ token: String) -> some View {
        switch (field, token) {
        case (.preset, "auto"), (.threads, "-1"): Text("Auto")
        case (.threads, "0"): Text("Max")
        case (.deinterlace, "yadif"): Text(verbatim: "YADIF")
        case (.deinterlace, "bwdif"): Text(verbatim: "BWDIF")
        case (.maximumWidth, "0"): Text("No limit")
        case (.maximumWidth, "3840"): Text(verbatim: "4K")
        case (.maximumWidth, "1920"): Text(verbatim: "1080p")
        case (.maximumWidth, "1280"): Text(verbatim: "720p")
        case (.maximumWidth, "720"): Text(verbatim: "480p")
        default: Text(verbatim: token)
        }
    }

    private func binding(_ field: Field) -> Binding<String> {
        Binding(get: { draft[field, default: ""] }, set: { draft[field] = $0 })
    }

    private func present(_ configuration: AdministrationEncodingConfiguration) {
        draft = Dictionary(uniqueKeysWithValues: provider.fields.map { ($0, configuration.text($0)) })
        original = configuration
        issue = nil
    }

    private func reload() {
        original = nil
        draft = [:]
        issue = nil
        saved = false
        revision += 1
    }

    private func load() async {
        guard original == nil, isCurrent() else { return }
        do {
            let loaded = try await client.encodingConfiguration(for: provider, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            present(loaded)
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
                let updated = try await client.saveEncodingConfiguration(changes, from: original,
                                                                          for: provider, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                present(updated)
                saved = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                let failure = Issue(error, saving: true)
                if failure == .permission {
                    self.original = nil
                    draft = [:]
                }
                issue = failure
            }
        }
    }
}
