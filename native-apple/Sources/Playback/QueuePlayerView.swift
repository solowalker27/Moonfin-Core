import SwiftUI

struct QueuePlayerView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var queue: PlaybackQueue
    @State private var showsQueue = false
    @State private var secondsRemaining = 0

    let autoplay: Bool
    let allowRepeats: Bool
    let loadUpcoming: @MainActor () async -> [PlaybackRequest]
    let onFinish: (PlaybackRequest) -> Void
    let onPosition: (PlaybackRequest, Int64) -> Void

    private let autoplayDelay = 7

    init(
        request: PlaybackRequest,
        autoplay: Bool,
        allowRepeats: Bool = false,
        loadUpcoming: @escaping @MainActor () async -> [PlaybackRequest] = { [] },
        onFinish: @escaping (PlaybackRequest) -> Void,
        onPosition: @escaping (PlaybackRequest, Int64) -> Void
    ) {
        _queue = State(initialValue: PlaybackQueue(request: request))
        self.autoplay = autoplay
        self.allowRepeats = allowRepeats
        self.loadUpcoming = loadUpcoming
        self.onFinish = onFinish
        self.onPosition = onPosition
    }

    var body: some View {
        let request = queue.current
        let playbackID = queue.playbackID
        let countdown = countdownPrompt
        NativePlayerView(request: request, onFinish: {
            if queue.finish(playbackID: playbackID) { onFinish(request) }
        }, onPosition: { ticks in
            onPosition(request, ticks)
        }, onReplay: {
            if queue.playbackID == playbackID { queue.restartCurrent() }
        })
        .id(playbackID)
        .overlay(alignment: .topTrailing) { queueButton }
        .overlay(alignment: .bottomTrailing) {
            if let nextUp = queue.nextUp, let candidate = queue.upcoming.first, !advancesWithoutCountdown {
                nextUpCard(nextUp, title: candidate.title)
                    .padding()
            }
        }
        .sheet(isPresented: $showsQueue) { queueSheet }
        .preferredColorScheme(.dark)
        .task {
            let upcoming = await loadUpcoming()
            guard !Task.isCancelled else { return }
            queue.append(upcoming, allowRepeats: allowRepeats)
        }
        .task(id: countdown) {
            guard let countdown else { return }
            if advancesWithoutCountdown {
                queue.advance(countdown)
            } else {
                await runCountdown(for: countdown)
            }
        }
    }

    private var advancesWithoutCountdown: Bool { autoplay && queue.current.isAudio }

    private var countdownPrompt: PlaybackQueue.NextUp? {
        guard autoplay, !showsQueue, advancesWithoutCountdown || scenePhase == .active else { return nil }
        return queue.nextUp
    }

    @ViewBuilder
    private var queueButton: some View {
        if queue.previous != nil || !queue.upcoming.isEmpty {
            Button {
                showsQueue = true
            } label: {
                Label("Playback Queue", systemImage: "list.bullet.rectangle")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .accessibilityValue(queue.current.title)
            .accessibilityIdentifier("playback.queue")
            .padding()
            #if os(tvOS)
            .padding(.trailing, 90)
            #else
            .padding(.trailing, 54)
            #endif
        }
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                Section("Now Playing") {
                    Label(queue.current.title, systemImage: "play.fill")
                    if let previous = queue.previous {
                        Button("Previous: \(previous.title)", systemImage: "backward.end") {
                            if queue.playPrevious() { showsQueue = false }
                        }
                    }
                }
                Section("Up Next") {
                    if queue.upcoming.isEmpty {
                        Text("No upcoming titles").foregroundStyle(.secondary)
                    }
                    ForEach(Array(queue.upcoming.enumerated()), id: \.offset) { offset, entry in
                        Button(entry.title) {
                            if queue.playUpcoming(at: offset) { showsQueue = false }
                        }
                        .accessibilityIdentifier("playback.queue.item.\(entry.itemID)")
                    }
                    #if os(iOS)
                    .onDelete { queue.removeUpcoming(at: $0) }
                    .onMove { queue.moveUpcoming(from: $0, to: $1) }
                    #endif
                }
            }
            .navigationTitle("Playback Queue")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { showsQueue = false }
                }
                #if os(iOS)
                if !queue.upcoming.isEmpty {
                    ToolbarItem(placement: .primaryAction) { EditButton() }
                }
                #endif
            }
        }
    }

    private func nextUpCard(_ prompt: PlaybackQueue.NextUp, title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Next Up").font(.subheadline).foregroundStyle(.secondary)
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 12)
                Button("Dismiss Next Up", systemImage: "xmark") {
                    queue.dismissNextUp()
                }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("playback.next-up.dismiss")
            }
            if autoplay {
                let remaining = secondsRemaining > 0 ? secondsRemaining : autoplayDelay
                ProgressView(
                    value: Double(remaining), total: Double(autoplayDelay)
                ) {
                    Text("Playing in \(remaining) seconds")
                        .font(.caption)
                        .monospacedDigit()
                }
            }
            Button("Play Next", systemImage: "play.fill") { queue.advance(prompt) }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("playback.next-up.play")
        }
        .padding(20)
        .frame(maxWidth: 310, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
    }

    private func runCountdown(for prompt: PlaybackQueue.NextUp) async {
        do {
            for remaining in stride(from: autoplayDelay, through: 1, by: -1) {
                try Task.checkCancellation()
                secondsRemaining = remaining
                try await Task.sleep(for: .seconds(1))
            }
            try Task.checkCancellation()
            queue.advance(prompt)
        } catch {
            return
        }
    }
}
