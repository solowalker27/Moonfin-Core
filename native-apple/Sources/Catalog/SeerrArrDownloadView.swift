import SwiftUI

@MainActor
@Observable
final class SeerrArrQueueState {
    struct Scope: Equatable {
        let target: SeerrArrTarget?
        var seasons: [Int] = []
    }

    private var scope: Scope?
    private var trackingID: UUID?
    private var fetchID: UUID?
    private(set) var queue: SeerrArrQueue?
    private(set) var replacing = false
    private(set) var error: String?

    func progress(fallback: SeerrDownloadProgress?) -> SeerrDownloadProgress? {
        queue?.inArr == true ? queue?.progress : fallback
    }

    func hasStatus(fallback: SeerrDownloadProgress?) -> Bool {
        progress(fallback: fallback) != nil || queue?.wait != nil || error != nil || replacing
    }

    func track(_ scope: Scope, using client: SeerrArrQueueClient) async {
        if self.scope != scope {
            queue = nil
            error = nil
            self.scope = scope
        }
        let id = UUID()
        trackingID = id
        guard let target = scope.target, await client.isAvailable(),
              !Task.isCancelled, trackingID == id else { return }

        while !Task.isCancelled, trackingID == id {
            await refresh(target: target, seasons: scope.seasons, using: client)
            if replacing {
                guard (try? await Task.sleep(for: SeerrDownloadProgress.refreshInterval)) != nil else { return }
                continue
            }
            let delay = queue?.progress == nil ? queue?.wait?.nextPollDelay : SeerrDownloadProgress.refreshInterval
            guard let delay, (try? await Task.sleep(for: delay)) != nil else { return }
        }
    }

    func replace(_ id: Int, using client: SeerrArrQueueClient) async {
        guard !replacing, let queue, queue.removableItem?.id == id, let scope, let target = scope.target else { return }
        replacing = true
        fetchID = nil
        error = nil
        do {
            try await client.remove(id, from: queue)
        } catch {
            if self.scope == scope { self.error = error.localizedDescription }
            replacing = false
            return
        }
        replacing = false
        guard self.scope == scope else { return }
        self.queue = nil
        await refresh(target: target, seasons: scope.seasons, using: client)
    }

    private func refresh(target: SeerrArrTarget, seasons: [Int], using client: SeerrArrQueueClient) async {
        guard !replacing else { return }
        let id = UUID()
        fetchID = id
        let current = await client.queue(for: target)?.scoped(to: seasons)
        guard !Task.isCancelled, fetchID == id, !replacing, scope?.target == target, scope?.seasons == seasons else { return }
        queue = current
    }
}

struct SeerrArrDownloadRows: View {
    let tracker: SeerrArrQueueState
    let fallback: SeerrDownloadProgress?
    let quality: SeerrRequestQuality
    let client: SeerrArrQueueClient

    @State private var confirmedID: Int?
    @State private var confirming = false

    var body: some View {
        if let progress = tracker.progress(fallback: fallback) {
            SeerrDownloadProgressView(progress: progress, quality: quality)
            if let reason = progress.reason {
                Text(reason).foregroundStyle(.secondary)
            }
        } else if let wait = tracker.queue?.wait {
            SeerrArrWaitView(wait: wait)
        }

        if let item = tracker.queue?.removableItem, let id = item.id {
            Button("Find Another Release", systemImage: "arrow.trianglehead.clockwise", role: .destructive) {
                confirmedID = id
                confirming = true
            }
            .disabled(tracker.replacing)
            .accessibilityIdentifier("seerr.arr.replace")
            .alert("Find Another Release?", isPresented: $confirming) {
                Button("Keep Release", role: .cancel) { confirmedID = nil }
                Button("Find Another Release", role: .destructive) {
                    guard let confirmedID else { return }
                    Task { await tracker.replace(confirmedID, using: client) }
                    self.confirmedID = nil
                }
            } message: {
                Text(item.title.map { "Remove and blocklist \($0) so the server can search for another release." }
                     ?? "Remove this download and blocklist the release so the server can search again.")
            }
        }

        if tracker.replacing { ProgressView("Replacing Release") }
        if let error = tracker.error { Text(error).foregroundStyle(.secondary) }
    }
}

struct SeerrArrWaitView: View {
    let wait: SeerrArrWait

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(wait.state.title)
            if let date = wait.date {
                if wait.state == .notFound {
                    Text("Last checked \(date, style: .relative) ago")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if date > Date() {
                    Text(date, format: .dateTime.month().day().year())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
