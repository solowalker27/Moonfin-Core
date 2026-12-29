import SwiftUI

struct SyncPlayQueueView: View {
    let coordinator: SyncPlayCoordinator
    var close: (() -> Void)? = nil
    @State private var confirmsClear = false

    var body: some View {
        List {
            Section("Playback Options") {
                Picker("Repeat", selection: Binding(
                    get: { coordinator.queue?.repeatMode ?? .none },
                    set: { send(.repeatMode($0)) }
                )) {
                    Text("Off").tag(SyncPlayQueue.RepeatMode.none)
                    Text("One").tag(SyncPlayQueue.RepeatMode.one)
                    Text("All").tag(SyncPlayQueue.RepeatMode.all)
                }
                .disabled(coordinator.queue == nil)
                .accessibilityIdentifier("syncPlay.queue.repeat")
                Toggle("Shuffle", isOn: Binding(
                    get: { coordinator.queue?.shuffleMode == .shuffled },
                    set: { send(.shuffle($0 ? .shuffled : .sorted)) }
                ))
                .disabled(coordinator.queue == nil)
                .accessibilityIdentifier("syncPlay.queue.shuffle")
                Toggle("Don’t Wait for This Device", isOn: Binding(
                    get: { coordinator.ignoreWait },
                    set: { send(.ignoreWait($0)) }
                ))
                .disabled(coordinator.changingIgnoreWait)
                .accessibilityIdentifier("syncPlay.queue.ignoreWait")
            }
            Section("Items") {
                if let queue = coordinator.queue, !queue.items.isEmpty {
                    ForEach(Array(queue.items.enumerated()), id: \.element.id) { index, item in
                        queueRow(item, index: index, queue: queue)
                    }
                    Button("Clear Queue", systemImage: "trash", role: .destructive) { confirmsClear = true }
                        .accessibilityIdentifier("syncPlay.queue.clear")
                } else {
                    Text("The group queue is empty.").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Group Queue")
        .toolbar {
            if let close {
                ToolbarItem(placement: .cancellationAction) { Button("Done", action: close) }
            }
        }
        .task(id: coordinator.queue?.items) { await coordinator.loadQueueTitles() }
        .confirmationDialog("Clear the group queue?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Keep Current Item") { send(.remove([], clear: true, clearPlayingItem: false)) }
            Button("Clear All Items", role: .destructive) { send(.remove([], clear: true, clearPlayingItem: true)) }
        }
    }

    private func queueRow(_ item: SyncPlayQueueItem, index: Int, queue: SyncPlayQueue) -> some View {
        let title = coordinator.queueTitles[item.itemID] ?? "Item \(index + 1)"
        let current = queue.currentItem?.id == item.id
        return Button {
            send(.select(item.id))
        } label: {
            Label(title, systemImage: current ? "play.fill" : "film")
        }
        .accessibilityValue(current ? "Now Playing" : "")
        .accessibilityIdentifier("syncPlay.queue.item.\(item.id)")
        .contextMenu {
            if index > 0 {
                Button("Move Up", systemImage: "arrow.up") { send(.move(item.id, index: index - 1)) }
            }
            if index + 1 < queue.items.count {
                Button("Move Down", systemImage: "arrow.down") { send(.move(item.id, index: index + 1)) }
            }
            Button("Remove from Queue", systemImage: "trash", role: .destructive) {
                send(.remove([item.id], clear: false, clearPlayingItem: false))
            }
        }
    }

    private func send(_ action: SyncPlayRequest) { Task { await coordinator.perform(action) } }
}
