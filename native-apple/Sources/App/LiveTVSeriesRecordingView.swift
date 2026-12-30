import SwiftUI

struct LiveTVSeriesRecordingView: View {
    static var confirmedSaveMessage: String {
        String(localized: LocalizedStringResource("Series recording updated"))
    }

    let client: LiveTVClient
    let timerID: String
    let name: String
    var requiresExactResponses = false
    var dismissesAfterSave = true
    var beforeSaving: (() async throws -> Void)?
    var onCancelled: (() -> Void)?
    var onSaved: (@MainActor (SeriesRecordingSettings, SeriesRecordingSettings) async throws -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var original: SeriesRecordingSettings?
    @State private var draft: SeriesRecordingSettings?
    @State private var loadError: String?
    @State private var operationError: String?
    @State private var retry = 0
    @State private var confirmingCancellation = false
    @State private var choosesEpisodes = false
    @State private var operation: Task<Void, Never>?

    var body: some View {
        Group {
            if let draft = Binding($draft) {
                form(draft)
                    .disabled(operation != nil)
            } else if let loadError {
                ContentUnavailableView {
                    Label("Series Settings Unavailable", systemImage: "calendar")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") { retry += 1 }
                    cancellationButton
                }
            } else {
                ProgressView("Loading Series Settings")
            }
        }
        .navigationTitle("Series Settings")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if !showsSaveInForm { saveButton }
            }
        }
        .task(id: retry) {
            if original == nil { await load() }
        }
        .onDisappear { operation?.cancel() }
        .confirmationDialog("Cancel this series recording?", isPresented: $confirmingCancellation, titleVisibility: .visible) {
            Button("Cancel Recording", role: .destructive, action: cancelRecording)
        }
        .alert("Series Recording", isPresented: Binding(
            get: { operationError != nil }, set: { if !$0 { operationError = nil } }
        )) {
            Button("OK", role: .cancel) { operationError = nil }
        } message: { Text(operationError ?? "") }
    }

    private var showsSaveInForm: Bool {
        #if os(tvOS)
        onSaved != nil
        #else
        false
        #endif
    }

    private var saveButton: some View {
        Button("Save", action: save)
            .disabled(operation != nil || draft == nil || draft == original)
            .accessibilityIdentifier("dvr.series.save")
    }

    private func form(_ settings: Binding<SeriesRecordingSettings>) -> some View {
        Form {
            Section(name) {
                episodePicker(settings.episodes)
                if let recordAnyChannel = Binding(settings.recordAnyChannel) {
                    Toggle("Record on Any Channel", isOn: recordAnyChannel)
                        .accessibilityIdentifier("dvr.series.anyChannel")
                    if !recordAnyChannel.wrappedValue, let channelName = settings.wrappedValue.channelName, !channelName.isEmpty {
                        LabeledContent("Assigned Channel", value: channelName)
                    }
                }
            }
            if showsSaveInForm {
                Section { saveButton }
            }
            if settings.wrappedValue.prePaddingSeconds != nil || settings.wrappedValue.postPaddingSeconds != nil {
                Section("Recording Padding") {
                    if let prePadding = Binding(settings.prePaddingSeconds) {
                        paddingPicker("Before Start", selection: prePadding, original: original?.prePaddingSeconds)
                            .accessibilityIdentifier("dvr.series.prePadding")
                    }
                    if let postPadding = Binding(settings.postPaddingSeconds) {
                        paddingPicker("After End", selection: postPadding, original: original?.postPaddingSeconds)
                            .accessibilityIdentifier("dvr.series.postPadding")
                    }
                }
            }
            if let keep = Binding(settings.keepUpTo) {
                Section {
                    Picker("Keep Most Recent", selection: keep) {
                        ForEach(choices([0, 1, 2, 3, 5, 10, 15, 25, 50], including: original?.keepUpTo), id: \.self) { count in
                            Text(count == 0 ? "Unlimited" : String(count)).tag(count)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("dvr.series.keep")
                } header: {
                    Text("Retention")
                } footer: {
                    Text("The server can delete older recordings when this limit is reached.")
                }
            }
            if onCancelled != nil {
                Section { cancellationButton }
            }
        }
    }

    @ViewBuilder private func episodePicker(_ selection: Binding<SeriesRecordingEpisodes>) -> some View {
        if showsSaveInForm {
            Button {
                choosesEpisodes = true
            } label: {
                LabeledContent("Episodes", value: selection.wrappedValue.title)
            }
            .accessibilityIdentifier("dvr.series.episodes")
            .confirmationDialog("Episodes", isPresented: $choosesEpisodes, titleVisibility: .visible) {
                ForEach(SeriesRecordingEpisodes.allCases) { mode in
                    Button(mode.title) { selection.wrappedValue = mode }
                }
            }
        } else {
            Picker("Episodes", selection: selection) {
                ForEach(SeriesRecordingEpisodes.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.navigationLink)
            .accessibilityIdentifier("dvr.series.episodes")
        }
    }

    @ViewBuilder private var cancellationButton: some View {
        if onCancelled != nil {
            Button("Cancel Series Recording", role: .destructive) { confirmingCancellation = true }
                .disabled(operation != nil)
                .accessibilityIdentifier("dvr.series.cancelRecording")
        }
    }

    private func paddingPicker(_ title: String, selection: Binding<Int>, original: Int?) -> some View {
        Picker(title, selection: selection) {
            ForEach(choices([0, 60, 120, 180, 300, 600, 900, 1800, 3600], including: original), id: \.self) { seconds in
                Text(seconds == 0 ? "None" : Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide))).tag(seconds)
            }
        }
        .pickerStyle(.navigationLink)
    }

    private func choices(_ defaults: [Int], including original: Int?) -> [Int] {
        guard let original, !defaults.contains(original) else { return defaults }
        return (defaults + [original]).sorted()
    }

    private func load() async {
        loadError = nil
        do {
            let settings = try await client.seriesRecording(timerID, exactResponse: requiresExactResponses)
            try Task.checkCancellation()
            original = settings
            draft = settings
        } catch where Task.isCancelled {
            return
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func save() {
        guard operation == nil, let original, let draft, original != draft else { return }
        perform(dismissOnSuccess: dismissesAfterSave) {
            try await client.updateSeriesRecording(timerID, original: original, draft: draft,
                                                   exactResponse: requiresExactResponses, beforeMutation: beforeSaving)
            if let onSaved {
                try Task.checkCancellation()
                try await onSaved(original, draft)
            }
        }
    }

    private func cancelRecording() {
        guard operation == nil, let onCancelled else { return }
        perform {
            try await client.cancel(timerID, series: true)
            onCancelled()
        }
    }

    private func perform(dismissOnSuccess: Bool = true, _ action: @escaping () async throws -> Void) {
        operation = Task {
            defer { operation = nil }
            do {
                try await action()
                if !Task.isCancelled, dismissOnSuccess { dismiss() }
            } catch where Task.isCancelled {
                return
            } catch {
                operationError = error.localizedDescription
            }
        }
    }
}
