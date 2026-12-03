import Foundation
import Observation

@MainActor
@Observable
final class RommAccountModel {
    private let client: MoonbaseGamesClient
    @ObservationIgnored private var request: Task<RommAccount, Error>?
    @ObservationIgnored private var currentOperation: UUID?
    private(set) var account: RommAccount?
    private(set) var failure: String?
    private(set) var busy = false

    init(client: MoonbaseGamesClient) {
        self.client = client
    }

    func refresh() async {
        await update(.read, showProgress: true)
    }

    func check(_ challenge: RommLinkCode) async {
        guard account?.pending == challenge else { return }
        await update(.read, showProgress: false)
    }

    func start() async {
        await update(.start, showProgress: true)
    }

    func unlink() async {
        await update(.unlink, showProgress: true)
    }

    private func update(_ action: RommAccountAction, showProgress: Bool) async {
        guard !busy, showProgress || request == nil else { return }
        let superseded = request
        superseded?.cancel()
        let operation = UUID()
        let client = self.client
        let task = Task {
            if let superseded { _ = await superseded.result }
            try Task.checkCancellation()
            return try await client.account(action)
        }
        currentOperation = operation
        request = task
        busy = showProgress
        defer {
            if currentOperation == operation {
                currentOperation = nil
                request = nil
                busy = false
            }
        }
        do {
            let updated = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled, currentOperation == operation else { return }
            account = updated
            failure = nil
        } catch {
            guard !Task.isCancelled, currentOperation == operation, !(error is CancellationError) else { return }
            failure = action == .read ? "Moonfin couldn’t check the RomM account." : "Moonfin couldn’t update the RomM account."
        }
    }
}
