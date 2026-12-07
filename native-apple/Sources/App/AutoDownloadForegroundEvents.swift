#if os(iOS)
import Foundation

@MainActor
final class AutoDownloadEventDebouncer {
    private struct Scope {
        let session: ServerSession
        let canCheck: (ServerSession) -> Bool
        let perform: (ServerSession) async -> Void
    }

    private struct Check {
        let id: UUID
        let task: Task<Void, Never>
    }

    private static let socketDelay: Duration = .seconds(30)
    private static let playbackDelay: Duration = .seconds(3)
    private let wait: @MainActor (Duration) async throws -> Void
    private var scope: Scope?
    private var pending: Task<Void, Never>?
    private var playbackCheckPending = false
    private var running: Check?

    init(wait: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.wait = wait
    }

    func configure(session: ServerSession?, canCheck: @escaping (ServerSession) -> Bool,
                   perform: @escaping (ServerSession) async -> Void) {
        if scope?.session != session { stop() }
        guard let session else { return }
        scope = Scope(session: session, canCheck: canCheck, perform: perform)
    }

    func stop() {
        scope = nil
        pending?.cancel()
        pending = nil
        playbackCheckPending = false
        running?.task.cancel()
        running = nil
    }

    func receive(_ frame: Data, from session: ServerSession) {
        guard let scope, scope.session == session, scope.canCheck(session),
              Self.triggersCheck(frame, userID: session.userID) else { return }
        schedule(session, delay: Self.socketDelay, playback: false)
    }

    func playbackStopped(for session: ServerSession) {
        guard let scope, scope.session == session, scope.canCheck(session) else { return }
        schedule(session, delay: Self.playbackDelay, playback: true)
    }

    func readyChanged(for session: ServerSession) {
        guard let scope, scope.session == session, scope.canCheck(session) else { return }
        schedule(session, delay: Self.playbackDelay, playback: false)
    }

    private func schedule(_ session: ServerSession, delay: Duration, playback: Bool) {
        guard !playbackCheckPending else { return }
        pending?.cancel()
        playbackCheckPending = playback
        pending = Task { [weak self, wait] in
            do { try await wait(delay) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.checkAfterDelay(for: session)
        }
    }

    private func checkAfterDelay(for session: ServerSession) async {
        // Let a check already underway finish. A burst can leave one follow-up pending.
        if let running { await running.task.value }
        guard !Task.isCancelled else { return }
        pending = nil
        playbackCheckPending = false
        guard let scope, scope.session == session, scope.canCheck(session) else { return }
        let id = UUID()
        let task = Task {
            guard !Task.isCancelled, scope.canCheck(session) else { return }
            await scope.perform(session)
        }
        running = Check(id: id, task: task)
        await task.value
        if running?.id == id { running = nil }
    }

    private static func triggersCheck(_ frame: Data, userID: String) -> Bool {
        guard frame.count <= RemoteReceiverEvent.maximumMessageSize,
              let envelope = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
              let fields = envelope["Data"] as? [String: Any] else { return false }
        switch envelope["MessageType"] as? String {
        case "LibraryChanged": return (fields["ItemsAdded"] as? [Any])?.isEmpty == false
        case "UserDataChanged": return fields["UserId"] as? String == userID
        default: return false
        }
    }
}
#endif
