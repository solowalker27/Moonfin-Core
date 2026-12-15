import SwiftUI

struct LiveTVSavedRecordingsView: View {
    private struct RecordingSection: Identifiable {
        let id: LiveTVRecordingShelf
        let recordings: [LiveTVItem]
    }

    private struct Collection {
        let scope: HomeLiveTV.Scope
        let revision: UUID
        let sections: [RecordingSection]
        let upcoming: [ScheduledLiveTVRecording]

        var recordingIDs: [String] { sections.flatMap { $0.recordings.map(\.id) } }

        func contains(_ recordingID: String) -> Bool {
            sections.contains { section in section.recordings.contains { $0.id == recordingID } }
        }

        func contains(_ artwork: LiveTVRecordingArtwork, in shelf: LiveTVRecordingShelf, revision: UUID?) -> Bool {
            guard revision == nil || self.revision == revision else { return false }
            return sections.first { $0.id == shelf }?.recordings.contains { $0.recordingArtwork == artwork } == true
        }
    }

    private struct PlaybackSelection: Hashable {
        let requestID = UUID()
        let scope: HomeLiveTV.Scope
        let recordingID: String
    }

    private struct UpcomingSelection: Hashable {
        let requestID = UUID()
        let scope: HomeLiveTV.Scope
        let timer: ScheduledLiveTVRecording
    }

    private struct UpcomingDetails {
        let scope: HomeLiveTV.Scope
        let channel: LiveTVItem
        let program: LiveTVProgram
    }

    let client: LiveTVClient
    var showsAllRecordings = false
    let play: (LiveTVItem) -> Void

    @Environment(Accounts.self) private var accounts
    @State private var collection: Collection?
    @State private var loadRevision = UUID()
    @State private var loadedError: String?
    @State private var statusRevision = UUID()
    @State private var status: MoonbaseIncompleteRecordingSnapshot?
    @State private var selection: PlaybackSelection?
    @State private var upcomingSelection: UpcomingSelection?
    @State private var upcomingDetails: UpcomingDetails?
    @State private var selectionError: String?

    private var moonbase: MoonbaseIncompleteRecordingsClient { .init(session: client.session) }
    private var scope: HomeLiveTV.Scope? { HomeLiveTV.scope(session: client.session, accounts: accounts) }

    var body: some View {
        List {
            if let scope {
                if !showsAllRecordings {
                    NavigationLink {
                        LiveTVSavedRecordingsView(client: client, showsAllRecordings: true, play: play)
                    } label: {
                        Label("All Recordings", systemImage: "list.bullet")
                    }
                }
                if let collection, collection.scope == scope {
                    sections(collection)
                } else if let loadedError {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(loadedError).foregroundStyle(.secondary)
                        Button("Try Again") { Task { await load(scope) } }
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle(showsAllRecordings ? Text("All Recordings") : Text("Recordings"))
        .task(id: scope) {
            if let scope, collection?.scope != scope {
                await load(scope)
            }
        }
        .task(id: statusRevision) {
            await loadIncomplete()
        }
        .task(id: selection) {
            if let selection { await open(selection) }
        }
        .task(id: upcomingSelection) {
            if let upcomingSelection { await openUpcoming(upcomingSelection) }
        }
        .navigationDestination(isPresented: Binding(
            get: { upcomingDetails != nil && upcomingDetails?.scope == scope },
            set: { if !$0 { upcomingDetails = nil } }
        )) {
            if let upcomingDetails, upcomingDetails.scope == scope {
                LiveTVScheduledProgramDetail(program: upcomingDetails.program, channel: upcomingDetails.channel)
            }
        }
        .onChange(of: scope) { _, _ in
            selection = nil
            upcomingSelection = nil
            upcomingDetails = nil
            selectionError = nil
        }
        .onDisappear {
            selection = nil
            upcomingSelection = nil
            loadRevision = UUID()
        }
        #if os(iOS)
        .refreshable {
            if let scope { await load(scope) }
        }
        #endif
        .alert("Recordings", isPresented: Binding(
            get: { selectionError != nil }, set: { if !$0 { selectionError = nil } }
        )) {
            Button("OK", role: .cancel) { selectionError = nil }
        } message: {
            Text(selectionError ?? "")
        }
    }

    @ViewBuilder
    private func sections(_ collection: Collection) -> some View {
        if collection.upcoming.isEmpty && collection.recordingIDs.isEmpty {
            ContentUnavailableView("No Recordings", systemImage: "record.circle")
        }
        if !collection.upcoming.isEmpty {
            UpcomingRecordingsSection(recordings: collection.upcoming, isOpening: selection != nil || upcomingSelection != nil) { timer in
                upcomingSelection = UpcomingSelection(scope: collection.scope, timer: timer)
            }
        }
        ForEach(collection.sections) { section in
            if !section.recordings.isEmpty {
                if section.id == .all {
                    recordingRows(section, in: collection)
                } else {
                    Section {
                        recordingRows(section, in: collection)
                    } header: {
                        Text(section.id.title)
                    }
                }
            }
        }
    }

    private func recordingRows(_ section: RecordingSection, in snapshot: Collection) -> some View {
        ForEach(section.recordings) { recording in
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    selection = PlaybackSelection(scope: snapshot.scope, recordingID: recording.id)
                } label: {
                    if let artwork = recording.recordingArtwork {
                        // A server can replace backdrop index zero without changing its tag.
                        let revision = artwork.type == .backdrop ? snapshot.revision : nil
                        HStack(spacing: 12) {
                            SavedRecordingArtworkView(client: client, scope: snapshot.scope, artwork: artwork, revision: revision) {
                                scope == snapshot.scope && collection?.contains(artwork, in: section.id, revision: revision) == true
                            }
                            Text(recording.name)
                                .multilineTextAlignment(.leading)
                        }
                    } else {
                        Label(recording.name, systemImage: "play.circle")
                    }
                }
                .buttonStyle(.borderless)
                .disabled(selection != nil || upcomingSelection != nil)
                if let status {
                    MoonbaseRecordingStatusView(client: moonbase, snapshot: status, recordingID: recording.id) {
                        self.status?.remove(recording.id)
                        statusRevision = UUID()
                    }
                }
            }
        }
    }

    private func load(_ expected: HomeLiveTV.Scope) async {
        guard scope == expected else { return }
        let revision = UUID()
        loadRevision = revision
        loadedError = nil
        do {
            let firstShelf: LiveTVRecordingShelf = showsAllRecordings ? .all : .recent
            let first = try await client.recordings(in: firstShelf)
            guard !Task.isCancelled, scope == expected, loadRevision == revision else { return }
            var sections = [RecordingSection(id: firstShelf, recordings: first)]
            var upcoming: [ScheduledLiveTVRecording] = []
            if !showsAllRecordings {
                async let timers = upcomingTimers()
                async let series = recordingSection(in: .series)
                async let movies = recordingSection(in: .movies)
                async let sports = recordingSection(in: .sports)
                async let kids = recordingSection(in: .kids)
                let categories = await [series, movies, sports, kids]
                sections.append(contentsOf: categories)
                upcoming = await timers
            }
            guard !Task.isCancelled, scope == expected, loadRevision == revision else { return }
            collection = Collection(scope: expected, revision: revision, sections: sections, upcoming: upcoming)
            status = nil
            statusRevision = UUID()
        } catch {
            guard !Task.isCancelled, scope == expected, loadRevision == revision else { return }
            loadedError = error.localizedDescription
        }
    }

    private func recordingSection(in shelf: LiveTVRecordingShelf) async -> RecordingSection {
        let recordings = (try? await client.recordings(in: shelf)) ?? []
        return RecordingSection(id: shelf, recordings: recordings)
    }

    private func upcomingTimers() async -> [ScheduledLiveTVRecording] {
        let timers = (try? await client.timers()) ?? []
        return ScheduledLiveTVRecording.next24Hours(timers, at: .now)
    }

    private func loadIncomplete() async {
        guard let collection, scope == collection.scope else { return }
        let revision = statusRevision
        let confirmed = try? await moonbase.load(recordingIDs: collection.recordingIDs)
        guard !Task.isCancelled, scope == collection.scope, statusRevision == revision else { return }
        status = confirmed
    }

    private func open(_ target: PlaybackSelection) async {
        defer {
            if selection == target { selection = nil }
        }
        func isCurrent() -> Bool {
            scope == target.scope && selection == target && collection?.contains(target.recordingID) == true
        }
        guard !Task.isCancelled, isCurrent() else { return }
        do {
            let recording = try await client.recordedItem(id: target.recordingID)
            guard !Task.isCancelled, isCurrent() else { return }
            play(recording)
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            selectionError = error.localizedDescription
        }
    }

    private func openUpcoming(_ target: UpcomingSelection) async {
        defer {
            if upcomingSelection == target { upcomingSelection = nil }
        }
        func isCurrent() -> Bool {
            scope == target.scope && upcomingSelection == target && collection?.upcoming.contains(target.timer) == true
        }
        guard !Task.isCancelled, isCurrent() else { return }
        do {
            let detail = try await client.upcomingRecordingDetails(target.timer, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            upcomingDetails = UpcomingDetails(scope: target.scope, channel: detail.channel, program: detail.program)
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            selectionError = error.localizedDescription
        }
    }
}

private struct SavedRecordingArtworkView: View {
    private struct Selection: Hashable {
        let scope: HomeLiveTV.Scope
        let artwork: LiveTVRecordingArtwork
        let revision: UUID?
    }

    private struct LoadedArtwork {
        let selection: Selection
        let image: CGImage
    }

    let client: LiveTVClient
    let scope: HomeLiveTV.Scope
    let artwork: LiveTVRecordingArtwork
    let revision: UUID?
    let isCurrent: () -> Bool

    @State private var loaded: LoadedArtwork?

    private var selection: Selection { Selection(scope: scope, artwork: artwork, revision: revision) }

    var body: some View {
        Group {
            if let loaded, loaded.selection == selection, isCurrent() {
                Image(decorative: loaded.image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "play.circle")
            }
        }
        .frame(width: 64, height: 40)
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: selection) {
            let expected = selection
            loaded = nil
            guard isCurrent(), let image = try? await client.recordingArtwork(for: expected.artwork, isCurrent: isCurrent),
                  !Task.isCancelled, isCurrent() else { return }
            loaded = LoadedArtwork(selection: expected, image: image)
        }
    }
}

private struct UpcomingRecordingsSection: View {
    let recordings: [ScheduledLiveTVRecording]
    let isOpening: Bool
    let open: (ScheduledLiveTVRecording) -> Void

    var body: some View {
        Section("Scheduled in Next 24 Hours") {
            ForEach(recordings, id: \.id) { timer in
                if timer.upcomingAiring != nil {
                    Button { open(timer) } label: { title(timer) }
                        .disabled(isOpening)
                        .accessibilityIdentifier("dvr.upcoming." + timer.id)
                } else {
                    title(timer)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("dvr.upcoming." + timer.id)
                }
            }
        }
    }

    private func title(_ timer: ScheduledLiveTVRecording) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                if let title = timer.upcomingTitle { Text(title) }
                else { Text("Scheduled Recording") }
                if let start = timer.start {
                    Text(start, format: .dateTime.weekday(.abbreviated).hour().minute())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: timer.isRecording ? "record.circle" : "calendar.badge.clock")
                .foregroundStyle(timer.isRecording ? Color.red : Color.accentColor)
        }
    }
}

struct MoonbaseRecordingDetailStatus: View {
    let client: MoonbaseIncompleteRecordingsClient
    let recordingID: String

    @State private var snapshot: MoonbaseIncompleteRecordingSnapshot?

    var body: some View {
        Group {
            if let snapshot {
                MoonbaseRecordingStatusView(client: client, snapshot: snapshot, recordingID: recordingID) {
                    self.snapshot?.remove(recordingID)
                }
            }
        }
        .task(id: recordingID) {
            snapshot = nil
            if let value = try? await client.load(recordingIDs: [recordingID]), !Task.isCancelled {
                snapshot = value
            }
        }
    }
}

private struct MoonbaseRecordingStatusView: View {
    let client: MoonbaseIncompleteRecordingsClient
    let snapshot: MoonbaseIncompleteRecordingSnapshot
    let recordingID: String
    let onDismissed: () -> Void

    @State private var confirming = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        if let recording = snapshot.status(for: recordingID) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Incomplete", systemImage: "scissors")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("dvr.incomplete.badge." + recording.id)
                    Text(detail(recording))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if snapshot.canManage {
                    Menu {
                        Button("Keep as Complete", systemImage: "checkmark.circle") { confirming = true }
                    } label: {
                        Label("Recording Options", systemImage: "ellipsis.circle")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(operation != nil)
                    .accessibilityIdentifier("dvr.incomplete.options." + recording.id)
                }
            }
            .confirmationDialog("Mark this recording complete for everyone on the server?", isPresented: $confirming,
                                titleVisibility: .visible) {
                Button("Confirm") { keepAsComplete() }
            }
            .alert("Recording", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
            .onDisappear { operation?.cancel() }
        }
    }

    private func detail(_ recording: MoonbaseIncompleteRecording) -> String {
        var parts = ["\(recording.recordedMinutes) of \(recording.expectedMinutes) min"]
        switch recording.completeShowing {
        case .scheduled:
            if let scheduled = recording.scheduledStart {
                parts.append("Complete showing scheduled \(scheduled.formatted(date: .abbreviated, time: .shortened))")
                if let channel = recording.channelName, !channel.isEmpty { parts.append(channel) }
            }
        case .recorded:
            if let recorded = recording.recordedAt {
                parts.append("Complete copy recorded \(recorded.formatted(date: .abbreviated, time: .shortened))")
            }
        case .notFound:
            parts.append("No complete showing found")
        case .none:
            break
        }
        return parts.joined(separator: " · ")
    }

    private func keepAsComplete() {
        guard operation == nil else { return }
        operation = Task {
            defer { operation = nil }
            do {
                try await client.keepAsComplete(recordingID, from: snapshot)
                if !Task.isCancelled { onDismissed() }
            } catch where Task.isCancelled {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
