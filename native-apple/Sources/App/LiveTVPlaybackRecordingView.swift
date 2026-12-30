import SwiftUI

struct LiveTVPlaybackRecordingButton: View {
    let client: LiveTVClient
    let channelID: String
    var guideScope: LiveTVGuideProgramWatch? = nil
    var onRecordingChanged: (() -> Void)? = nil
    var authorizesSeriesEdit: (@MainActor () -> Bool)? = nil

    #if os(tvOS)
    @FocusState private var recordFocused: Bool
    #endif

    var body: some View {
        LiveTVPlaybackRecordingHost(client: client, channelID: channelID, guideScope: guideScope,
                                     onRecordingChanged: onRecordingChanged, authorizesSeriesEdit: authorizesSeriesEdit,
                                     restoreFocus: restoreGuideFocus) {
            status, hasGuideData, isOpening, open in
            if hasGuideData {
                let recording = status?.isRecording == true
                let button = Button("Record", systemImage: recording ? "record.circle.fill" : "record.circle", action: open)
                    .buttonStyle(.glass)
                    .tint(recording ? .red : nil)
                    .disabled(isOpening)
                    .accessibilityIdentifier(guideScope == nil ? "playback.liveRecording" : "playback.guide.liveRecording")
                    .accessibilityValue(recording ? "Recording in Progress" : "")
                    #if os(tvOS)
                    .focused($recordFocused)
                    #endif
                if guideScope != nil {
                    button.labelStyle(.titleAndIcon).fixedSize(horizontal: true, vertical: false)
                } else {
                    button.labelStyle(.iconOnly)
                }
            }
        }
    }

    private func restoreGuideFocus() {
        #if os(tvOS)
        guard let guideScope else { return }
        Task { @MainActor in
            await Task.yield()
            if guideScope.authorized() { recordFocused = true }
        }
        #endif
    }
}

struct LiveTVPlaybackRecordingHost<Content: View>: View {
    private struct Presentation: Identifiable {
        let visit = UUID()
        let airing: LiveTVRecordingAiring
        let client: LiveTVClient
        let guideScope: LiveTVGuideProgramWatch?

        var id: String { airing.id }
    }

    let client: LiveTVClient
    let channelID: String
    var guideScope: LiveTVGuideProgramWatch? = nil
    var onRecordingChanged: (() -> Void)? = nil
    var authorizesSeriesEdit: (@MainActor () -> Bool)? = nil
    var restoreFocus: () -> Void = {}
    @ViewBuilder let content: (LiveTVRecordingAiring?, Bool, Bool, @escaping () -> Void) -> Content

    @State private var status: LiveTVRecordingAiring?
    @State private var statusRevision = 0
    @State private var hasGuideData = true
    @State private var presented: Presentation?
    @State private var task: Task<Void, Never>?
    @State private var resultAfterClose: String?
    @State private var confirmedSeriesAfterClose: LiveTVRecordingAiring?
    @State private var message: String?

    var body: some View {
        content(status?.channelID == channelID ? status : nil, hasGuideData, task != nil, openRecording)
        .task(id: channelID) {
            while !Task.isCancelled {
                await refreshStatus()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .onDisappear { task?.cancel() }
        .sheet(item: $presented, onDismiss: finishPresentation) { selection in
            let details = recordingDetails(for: selection)
            #if os(tvOS)
            if selection.guideScope != nil {
                details.frame(idealWidth: 960, idealHeight: 560).presentationSizing(.fitted)
            } else {
                details
            }
            #else
            details
            #endif
        }
        .alert("Recording", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) {
                message = nil
                restoreFocus()
            }
        } message: { Text(message ?? "") }
    }

    private func recordingDetails(for selection: Presentation) -> LiveTVPlaybackRecordingView {
        let seriesAuthority: (@MainActor () -> Bool)? = authorizesSeriesEdit.map { authorize in
            { @MainActor in presented?.visit == selection.visit && authorize() }
        }
        return LiveTVPlaybackRecordingView(
            client: selection.client, airing: selection.airing, guideScope: selection.guideScope,
            authorizesSeriesEdit: seriesAuthority,
            onSeriesSaved: { latest in
                guard seriesAuthority?() == true else { return }
                confirmedSeriesAfterClose = latest
                resultAfterClose = LiveTVSeriesRecordingView.confirmedSaveMessage
                presented = nil
            }, onSuccess: { result in
                resultAfterClose = result
                presented = nil
            }
        )
    }

    private func refreshStatus() async {
        let revision = statusRevision
        do {
            try guideScope?.requireAuthorization()
            let latest = try await client.recordingAiring(channelID: channelID)
            guard !Task.isCancelled, statusRevision == revision else { return }
            try guideScope?.requireAuthorization()
            status = latest
            hasGuideData = latest != nil
        } catch {
            // Keep the control available on a temporary guide or timer error.
        }
    }

    private func openRecording() {
        guard task == nil else { return }
        task = Task {
            defer { task = nil }
            do {
                try guideScope?.requireAuthorization()
                let latest = try await client.recordingAiring(channelID: channelID)
                guard !Task.isCancelled else { return }
                try guideScope?.requireAuthorization()
                status = latest
                hasGuideData = latest != nil
                if let latest {
                    presented = Presentation(airing: latest, client: client, guideScope: guideScope)
                } else {
                    message = "There is no current program for this channel."
                }
            } catch where Task.isCancelled {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func finishPresentation() {
        if let resultAfterClose {
            self.resultAfterClose = nil
            if let confirmedSeriesAfterClose {
                self.confirmedSeriesAfterClose = nil
                guard confirmedSeriesAfterClose.channelID == channelID, authorizesSeriesEdit?() == true else { return }
                statusRevision += 1
                status = confirmedSeriesAfterClose
                hasGuideData = true
            } else if guideScope != nil {
                Task { await refreshStatus() }
            } else {
                status = nil
            }
            message = resultAfterClose
            onRecordingChanged?()
        } else {
            restoreFocus()
        }
    }
}

private struct LiveTVPlaybackRecordingView: View {
    private enum Prompt {
        case recordSeries, cancelCurrent, cancelSeries

        var title: String {
            switch self {
            case .recordSeries: "Record Series"
            case .cancelCurrent: "Cancel this recording?"
            case .cancelSeries: "Cancel this series recording?"
            }
        }
    }

    let client: LiveTVClient
    let airing: LiveTVRecordingAiring
    let guideScope: LiveTVGuideProgramWatch?
    let authorizesSeriesEdit: (@MainActor () -> Bool)?
    let onSeriesSaved: (LiveTVRecordingAiring) -> Void
    let onSuccess: (String) -> Void


    @Environment(\.dismiss) private var dismiss
    #if os(tvOS)
    @FocusState private var closeFocused: Bool
    #endif
    @State private var prompt: Prompt?
    @State private var recordingCurrent = false
    @State private var task: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            content
            .navigationTitle(airing.program.name)
            .toolbar {
                if guideScope == nil {
                    ToolbarItem(placement: .cancellationAction) { closeButton }
                }
            }
            #if os(tvOS)
            .defaultFocus($closeFocused, true)
            #endif
            .onDisappear { task?.cancel() }
            .confirmationDialog(prompt?.title ?? "Recording", isPresented: Binding(
                get: { prompt != nil }, set: { if !$0 { prompt = nil } }
            ), titleVisibility: .visible, presenting: prompt) { prompt in
                switch prompt {
                case .recordSeries:
                    ForEach(SeriesRecordingEpisodes.allCases) { mode in
                        Button(mode.title) { perform(.recordSeries, episodes: mode) }
                    }
                case .cancelCurrent:
                    Button("Cancel Recording", role: .destructive) { perform(.cancelProgram) }
                case .cancelSeries:
                    Button("Cancel Series", role: .destructive) { perform(.cancelSeries) }
                }
            }
            .alert("Recording", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    @ViewBuilder private var content: some View {
        if guideScope != nil {
            VStack(alignment: .leading, spacing: 0) {
                closeButton.buttonStyle(.bordered).padding(.horizontal).padding(.bottom, 8)
                options
            }
        } else {
            options
        }
    }

    private var closeButton: some View {
        Button("Close") { dismiss() }
            .accessibilityIdentifier("dvr.player.close")
            #if os(tvOS)
            .focused($closeFocused)
            #endif
    }

    private var options: some View {
        List {
            Section {
                if let start = airing.program.start, let end = airing.program.end, start < end {
                    Text(start..<end, format: Date.IntervalFormatStyle(date: .omitted, time: .shortened))
                        .foregroundStyle(.secondary)
                }
                if airing.program.title != airing.program.name { Text(airing.program.title) }
                if airing.isRecording {
                    Label("Recording in Progress", systemImage: "record.circle.fill")
                        .foregroundStyle(.red)
                }
                if airing.seriesTimerID != nil {
                    if airing.timerID == nil {
                        Text("This series rule skips the current airing.")
                            .foregroundStyle(.secondary)
                    }
                    if let next = airing.nextSeriesRecording {
                        LabeledContent("Next Series Recording", value: next.formatted(date: .abbreviated, time: .shortened))
                    } else {
                        Text("No upcoming series recording")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                if task != nil || recordingCurrent { ProgressView() }
                ForEach(airing.actions, id: \.self, content: action)
            }
            .disabled(task != nil || recordingCurrent)
        }
    }

    @ViewBuilder private func action(_ action: LiveTVRecordingAction) -> some View {
        switch action {
        case .recordProgram:
            LiveTVCurrentAiringRecordingButton(client: client, program: airing.program, channelID: airing.channelID,
                                              expectedAiring: airing,
                                              title: airing.program.isSeries == true ? "Record Current Episode" : "Record Current Program",
                                              busy: $recordingCurrent, authorize: { try guideScope?.requireAuthorization() }) { outcome in
                onSuccess(outcome.message)
            }
        case .cancelProgram:
            Button("Cancel Current Recording", systemImage: "minus.circle", role: .destructive) { prompt = .cancelCurrent }
        case .recordSeries:
            Button("Record Series", systemImage: "calendar.badge.plus") { prompt = .recordSeries }
        case .editSeries:
            if let timerID = airing.seriesTimerID {
                NavigationLink {
                    seriesEditor(timerID)
                } label: {
                    Label("Series Settings", systemImage: "calendar.badge.clock")
                }
            }
        case .cancelSeries:
            Button("Cancel Series Recording", systemImage: "calendar.badge.minus", role: .destructive) { prompt = .cancelSeries }
        }
    }

    private func seriesEditor(_ timerID: String) -> LiveTVSeriesRecordingView {
        var editor = LiveTVSeriesRecordingView(client: client, timerID: timerID, name: airing.program.name, beforeSaving: {
            try guideScope?.requireAuthorization()
            try await client.validateRecording(.editSeries, airing: airing)
            try guideScope?.requireAuthorization()
        })
        #if os(iOS)
        if let authorizesSeriesEdit, let target = LiveTVStandaloneGuideSeries(program: airing.program, channelID: airing.channelID),
           target.id == timerID {
            editor.requiresExactResponses = true
            editor.dismissesAfterSave = false
            editor.beforeSaving = {
                _ = try await client.currentPlayerSeriesAiring(airing.program, target: target, isCurrent: authorizesSeriesEdit)
            }
            editor.onSaved = { original, draft in
                let confirmed = try await client.currentPlayerSeriesAiring(
                    airing.program, target: target, savedEdit: (original, draft), isCurrent: authorizesSeriesEdit
                )
                let latest = try await client.recordingAiring(channelID: airing.channelID)
                try Task.checkCancellation()
                guard authorizesSeriesEdit() else { throw CancellationError() }
                try airing.validate(.editSeries, against: latest)
                guard let latest, latest.program.end == confirmed.end, latest.timerID == confirmed.timerID else {
                    throw LiveTVStandaloneGuideSeries.Failure.editNotConfirmed
                }
                onSeriesSaved(latest)
            }
        }
        #endif
        return editor
    }

    private func perform(_ action: LiveTVRecordingAction, episodes: SeriesRecordingEpisodes? = nil) {
        guard let target = airing.target(for: action) else { return }
        run {
            switch action {
            case .recordSeries:
                try await client.record(target, seriesEpisodes: episodes) {
                    try await client.validateRecording(action, airing: airing)
                    try guideScope?.requireAuthorization()
                }
                return "Series recording scheduled."
            case .cancelProgram, .cancelSeries:
                try await client.validateRecording(action, airing: airing)
                try guideScope?.requireAuthorization()
                try await client.cancel(target, series: action == .cancelSeries)
                return action == .cancelProgram ? "Recording canceled." : "Series recording canceled."
            case .recordProgram, .editSeries:
                return nil
            }
        }
    }

    private func run(_ operation: @escaping () async throws -> String?) {
        guard task == nil, !recordingCurrent else { return }
        task = Task {
            defer { task = nil }
            do {
                try guideScope?.requireAuthorization()
                if let message = try await operation(), !Task.isCancelled { onSuccess(message) }
            } catch where Task.isCancelled {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
