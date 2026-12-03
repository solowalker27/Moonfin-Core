import SwiftUI

struct LiveTVPlaybackRecordingButton: View {
    let client: LiveTVClient
    let channelID: String

    @State private var status: LiveTVRecordingAiring?
    @State private var hasGuideData = true
    @State private var presented: LiveTVRecordingAiring?
    @State private var task: Task<Void, Never>?
    @State private var resultAfterClose: String?
    @State private var message: String?

    var body: some View {
        Group {
            if hasGuideData {
                Button("Record", systemImage: status?.isRecording == true ? "record.circle.fill" : "record.circle") {
                    openRecording()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .tint(status?.isRecording == true ? .red : nil)
                .disabled(task != nil)
                .accessibilityIdentifier("playback.liveRecording")
                .accessibilityValue(status?.isRecording == true ? "Recording in Progress" : "")
            }
        }
        .task {
            while !Task.isCancelled {
                await refreshStatus()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .onDisappear { task?.cancel() }
        .sheet(item: $presented, onDismiss: finishPresentation) { airing in
            LiveTVPlaybackRecordingView(client: client, airing: airing) { result in
                resultAfterClose = result
                presented = nil
            }
        }
        .alert("Recording", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
    }

    private func refreshStatus() async {
        do {
            let latest = try await client.recordingAiring(channelID: channelID)
            guard !Task.isCancelled else { return }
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
                let latest = try await client.recordingAiring(channelID: channelID)
                guard !Task.isCancelled else { return }
                status = latest
                hasGuideData = latest != nil
                if let latest {
                    presented = latest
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
            message = resultAfterClose
            self.resultAfterClose = nil
            status = nil
        }
    }
}

private struct LiveTVPlaybackRecordingView: View {
    private enum Prompt {
        case recordSeries, cancelCurrent, cancelSeries
        case completeShowing(MoonbaseCompleteShowingOffer)

        var title: String {
            switch self {
            case .recordSeries: "Record Series"
            case .cancelCurrent: "Cancel this recording?"
            case .cancelSeries: "Cancel this series recording?"
            case .completeShowing: "This program has already started"
            }
        }
    }

    let client: LiveTVClient
    let airing: LiveTVRecordingAiring
    let onSuccess: (String) -> Void

    private var moonbase: MoonbaseCompleteShowingClient { MoonbaseCompleteShowingClient(session: client.session) }

    @Environment(\.dismiss) private var dismiss
    #if os(tvOS)
    @FocusState private var closeFocused: Bool
    #endif
    @State private var prompt: Prompt?
    @State private var task: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        NavigationStack {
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
                    if task != nil { ProgressView() }
                    ForEach(airing.actions, id: \.self, content: action)
                }
                .disabled(task != nil)
            }
            .navigationTitle(airing.program.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("dvr.player.close")
                        #if os(tvOS)
                        .focused($closeFocused)
                        #endif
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
                case .completeShowing(let offer):
                    Button("Record Now Only") { perform(.currentOnly, offer: offer) }
                    Button("Record Future Showing Only") { perform(.laterOnly, offer: offer) }
                    Button("Record Now and Future Showing") { perform(.currentAndLater, offer: offer) }
                    Button("Cancel", role: .cancel) {}
                }
            } message: { prompt in
                if case .completeShowing(let offer) = prompt { completeShowingDetails(offer) }
            }
            .alert("Recording", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    @ViewBuilder private func action(_ action: LiveTVRecordingAction) -> some View {
        switch action {
        case .recordProgram:
            Button(airing.program.isSeries == true ? "Record Current Episode" : "Record Current Program", systemImage: "record.circle") {
                recordProgram()
            }
        case .cancelProgram:
            Button("Cancel Current Recording", systemImage: "minus.circle", role: .destructive) { prompt = .cancelCurrent }
        case .recordSeries:
            Button("Record Series", systemImage: "calendar.badge.plus") { prompt = .recordSeries }
        case .editSeries:
            if let timerID = airing.seriesTimerID {
                NavigationLink {
                    LiveTVSeriesRecordingView(client: client, timerID: timerID, name: airing.program.name, beforeSaving: {
                        try await client.validateRecording(.editSeries, airing: airing)
                    })
                } label: {
                    Label("Series Settings", systemImage: "calendar.badge.clock")
                }
            }
        case .cancelSeries:
            Button("Cancel Series Recording", systemImage: "calendar.badge.minus", role: .destructive) { prompt = .cancelSeries }
        }
    }

    private func completeShowingDetails(_ offer: MoonbaseCompleteShowingOffer) -> Text {
        guard let showing = offer.showing else {
            return Text("Moonbase can look for a complete showing and schedule it when it appears in the guide.")
        }
        let time = showing.start.formatted(date: .abbreviated, time: .shortened)
        var lines = [showing.name, [time, showing.channel].compactMap { $0 }.joined(separator: " · ")]
        if !showing.description.isEmpty { lines.append(showing.description) }
        if !offer.canSearch { lines.append("Matched by title and description. Check that it is the same program.") }
        if showing.alreadyScheduled { lines.append("This showing is already scheduled.") }
        return Text(lines.joined(separator: "\n"))
    }

    private func recordProgram() {
        run {
            if let offer = try await moonbase.offer(for: airing) {
                try await client.validateRecording(.recordProgram, airing: airing)
                prompt = .completeShowing(offer)
                return nil
            }
            try await createCurrentRecording()
            return MoonbaseCompleteShowingWorkflow.Outcome.currentScheduled.message
        }
    }

    private func createCurrentRecording() async throws {
        try await client.record(airing.program.id) {
            try await client.validateRecording(.recordProgram, airing: airing)
        }
    }

    private func perform(_ choice: MoonbaseCompleteShowingWorkflow.Choice, offer: MoonbaseCompleteShowingOffer) {
        run {
            if choice != .currentOnly { try offer.validate(for: airing, session: client.session, at: .now) }
            return try await MoonbaseCompleteShowingWorkflow.run(choice, recordCurrent: createCurrentRecording) {
                try await moonbase.schedule(offer, for: airing) {
                    let latest = try await client.recordingAiring(channelID: airing.channelID)
                    try airing.validateCurrent(against: latest)
                }
            }.message
        }
    }

    private func perform(_ action: LiveTVRecordingAction, episodes: SeriesRecordingEpisodes? = nil) {
        guard let target = airing.target(for: action) else { return }
        run {
            switch action {
            case .recordSeries:
                try await client.record(target, seriesEpisodes: episodes) {
                    try await client.validateRecording(action, airing: airing)
                }
                return "Series recording scheduled."
            case .cancelProgram, .cancelSeries:
                try await client.validateRecording(action, airing: airing)
                try await client.cancel(target, series: action == .cancelSeries)
                return action == .cancelProgram ? "Recording canceled." : "Series recording canceled."
            case .recordProgram, .editSeries:
                return nil
            }
        }
    }

    private func run(_ operation: @escaping () async throws -> String?) {
        guard task == nil else { return }
        task = Task {
            defer { task = nil }
            do {
                if let message = try await operation(), !Task.isCancelled { onSuccess(message) }
            } catch where Task.isCancelled {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
