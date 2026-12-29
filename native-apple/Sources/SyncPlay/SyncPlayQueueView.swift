import SwiftUI

struct SyncPlayQueueView: View {
    let coordinator: SyncPlayCoordinator
    var close: (() -> Void)? = nil
    @State private var confirmsClear = false
    @State private var editError: String?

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
                if coordinator.editingUpcomingOccurrence {
                    ProgressView { Text("Updating...") }
                        .accessibilityIdentifier("syncPlay.queue.updating")
                }
                if let editError {
                    Text(editError)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("syncPlay.queue.editError")
                }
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
        .disabled(coordinator.editingUpcomingOccurrence)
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

    @ViewBuilder
    private func queueRow(_ item: SyncPlayQueueItem, index: Int, queue: SyncPlayQueue) -> some View {
        let title = coordinator.queueTitles[item.itemID] ?? "Item \(index + 1)"
        let current = queue.currentItem?.id == item.id
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            phoneQueueRow(item, title: title, index: index, queue: queue)
        } else {
            standardQueueRow(item, title: title, current: current, index: index, count: queue.items.count)
        }
        #else
        standardQueueRow(item, title: title, current: current, index: index, count: queue.items.count)
        #endif
    }

    private func standardQueueRow(_ item: SyncPlayQueueItem, title: String, current: Bool, index: Int, count: Int) -> some View {
        Button {
            send(.select(item.id))
        } label: {
            Label(title, systemImage: current ? "play.fill" : "film")
        }
        .accessibilityValue(current ? "Now Playing" : "")
        .accessibilityIdentifier("syncPlay.queue.item.\(item.id)")
        .contextMenu {
            queueActions(index: index, count: count) { send($0.request(for: item.id, index: index)) }
        }
    }

    #if os(iOS)
    private func phoneQueueRow(_ item: SyncPlayQueueItem, title: String, index: Int, queue: SyncPlayQueue) -> some View {
        let current = queue.currentItem?.id == item.id
        return HStack(spacing: 12) {
            Button {
                send(.select(item.id))
            } label: {
                HStack(spacing: 12) {
                    Group {
                        if current {
                            Image(systemName: "play.fill")
                        } else {
                            Text((index + 1).formatted()).monospacedDigit()
                        }
                    }
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 22)
                    Text(title)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(current ? "Now Playing" : (index + 1).formatted())
            .accessibilityIdentifier("syncPlay.queue.item.\(item.id)")
            .contextMenu {
                queueActions(index: index, count: queue.items.count) { edit($0, item: item, index: index, queue: queue) }
            }

            Menu {
                queueActions(index: index, count: queue.items.count) { edit($0, item: item, index: index, queue: queue) }
            } label: {
                Label("More Options", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .accessibilityIdentifier("syncPlay.queue.options.\(item.id)")
        }
    }

    private func edit(_ action: SyncPlayCoordinator.QueueEdit, item: SyncPlayQueueItem, index: Int, queue: SyncPlayQueue) {
        guard !coordinator.editingUpcomingOccurrence else { return }
        guard queue.currentItem != nil, index > queue.index else {
            guard let latest = coordinator.queue, latest.currentItem == queue.currentItem,
                  latest.items.indices.contains(index), latest.items[index] == item else { return }
            send(action.request(for: item.id, index: index))
            return
        }
        Task {
            editError = nil
            do {
                try await coordinator.editUpcomingOccurrence(item.id, edit: action)
            } catch is CancellationError {
            } catch {
                editError = error.localizedDescription
            }
        }
    }
    #endif

    @ViewBuilder
    private func queueActions(index: Int, count: Int, edit: @escaping (SyncPlayCoordinator.QueueEdit) -> Void) -> some View {
        if index > 0 {
            Button("Move Up", systemImage: "arrow.up") { edit(.move(by: -1)) }
        }
        if index + 1 < count {
            Button("Move Down", systemImage: "arrow.down") { edit(.move(by: 1)) }
        }
        Button("Remove from Queue", systemImage: "trash", role: .destructive) { edit(.remove) }
    }

    private func send(_ action: SyncPlayRequest) {
        guard !coordinator.editingUpcomingOccurrence else { return }
        Task { await coordinator.perform(action) }
    }
}
