import SwiftUI

struct LiveTVCurrentAiringRecordingButton: View {
    private struct Pending {
        let airing: LiveTVRecordingAiring
        let offer: MoonbaseCompleteShowingOffer
    }

    let client: LiveTVClient
    let program: LiveTVProgram
    let channelID: String
    var expectedAiring: LiveTVRecordingAiring? = nil
    let title: String
    @Binding var busy: Bool
    var authorize: () throws -> Void = {}
    let onResult: (MoonbaseCompleteShowingWorkflow.Outcome) -> Void

    @State private var pending: Pending?
    @State private var task: Task<Void, Never>?
    @State private var error: String?

    private var moonbase: MoonbaseCompleteShowingClient { .init(session: client.session) }

    var body: some View {
        Button(title, systemImage: "record.circle", action: prepare)
            .disabled(busy)
            .onDisappear { task?.cancel() }
            .confirmationDialog("This program has already started", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), titleVisibility: .visible, presenting: pending) { pending in
                Button("Record Now Only") { record(.currentOnly, pending: pending) }
                Button("Record Future Showing Only") { record(.laterOnly, pending: pending) }
                Button("Record Now and Future Showing") { record(.currentAndLater, pending: pending) }
                Button("Cancel", role: .cancel) {}
            } message: { pending in
                completeShowingDetails(pending.offer)
            }
            .alert("Recording", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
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

    private func prepare() {
        run {
            guard let airing = try await client.recordingAiring(channelID: channelID), airing.matchesProgram(program),
                  airing.target(for: .recordProgram) != nil else {
                throw LiveTVPlaybackRecordingError.airingChanged
            }
            try expectedAiring?.validate(.recordProgram, against: airing)
            try authorize()
            if let offer = try await moonbase.offer(for: airing) {
                try await client.validateRecording(.recordProgram, airing: airing)
                try authorize()
                pending = Pending(airing: airing, offer: offer)
                return nil
            }
            try await createCurrentRecording(airing)
            return .currentScheduled
        }
    }

    private func createCurrentRecording(_ airing: LiveTVRecordingAiring) async throws {
        try await client.record(airing.program.id) {
            try await client.validateRecording(.recordProgram, airing: airing)
            try authorize()
        }
    }

    private func record(_ choice: MoonbaseCompleteShowingWorkflow.Choice, pending: Pending) {
        run {
            let airing = pending.airing
            if choice != .currentOnly { try pending.offer.validate(for: airing, session: client.session, at: .now) }
            return try await MoonbaseCompleteShowingWorkflow.run(choice, recordCurrent: {
                try await createCurrentRecording(airing)
            }, scheduleLater: {
                try await moonbase.schedule(pending.offer, for: airing) {
                    let latest = try await client.recordingAiring(channelID: channelID)
                    try airing.validateCurrent(against: latest)
                    try authorize()
                }
            })
        }
    }

    private func run(_ operation: @escaping () async throws -> MoonbaseCompleteShowingWorkflow.Outcome?) {
        guard !busy else { return }
        busy = true
        task = Task {
            defer {
                task = nil
                busy = false
            }
            do {
                try authorize()
                if let result = try await operation(), !Task.isCancelled { onResult(result) }
            } catch where Task.isCancelled {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
