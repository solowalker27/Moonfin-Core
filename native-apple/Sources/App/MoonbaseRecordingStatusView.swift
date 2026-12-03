import SwiftUI

struct LiveTVSavedRecordingsView: View {
    let client: LiveTVClient
    let play: (LiveTVItem) -> Void

    @State private var recordingIDs: [String] = []
    @State private var refreshID = UUID()
    @State private var snapshot: MoonbaseIncompleteRecordingSnapshot?

    private var moonbase: MoonbaseIncompleteRecordingsClient { .init(session: client.session) }

    var body: some View {
        LiveTVList(title: "Recordings", empty: "No Recordings", load: loadRecordings) {
            EmptyView()
        } row: { recording in
            VStack(alignment: .leading, spacing: 6) {
                Button(recording.name, systemImage: "play.circle") { play(recording) }
                    .buttonStyle(.borderless)
                if let snapshot {
                    MoonbaseRecordingStatusView(client: moonbase, snapshot: snapshot, recordingID: recording.id) {
                        self.snapshot?.remove(recording.id)
                        refreshID = UUID()
                    }
                }
            }
        }
        .task(id: refreshID) {
            if let value = try? await moonbase.load(recordingIDs: recordingIDs), !Task.isCancelled {
                snapshot = value
            }
        }
    }

    private func loadRecordings() async throws -> [LiveTVItem] {
        let items = try await client.recordings()
        try Task.checkCancellation()
        recordingIDs = items.map(\.id)
        refreshID = UUID()
        return items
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
