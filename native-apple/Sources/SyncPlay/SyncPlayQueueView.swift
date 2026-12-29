import SwiftUI

struct SyncPlayQueueView: View {
    let coordinator: SyncPlayCoordinator
    var close: (() -> Void)? = nil
    @State private var confirmsClear = false
    @State private var editError: String?
    #if os(iOS)
    @State private var queueModeError: String?

    private var usesConfirmedQueueModes: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    #endif

    private var queueModeControlsDisabled: Bool {
        #if os(iOS)
        if usesConfirmedQueueModes { return !coordinator.canChangeQueueMode }
        #endif
        return coordinator.queue == nil
    }
    #if os(tvOS)
    private enum QueueFocus: Hashable {
        case item(String), options(String), repeatMode, shuffle, ignoreWait, clear, done
    }

    private struct EditFocus {
        let occurrence: String
        let originalItems: [SyncPlayQueueItem]
        var leftOrigin = false
    }

    @FocusState private var queueFocus: QueueFocus?
    @State private var editFocus: EditFocus?
    #endif

    var body: some View {
        List {
            Section("Playback Options") {
                Picker("Repeat", selection: Binding(
                    get: { coordinator.queue?.repeatMode ?? .none },
                    set: { changeQueueMode(.repeatMode($0)) }
                )) {
                    Text("Off").tag(SyncPlayQueue.RepeatMode.none)
                    Text("One").tag(SyncPlayQueue.RepeatMode.one)
                    Text("All").tag(SyncPlayQueue.RepeatMode.all)
                }
                .disabled(queueModeControlsDisabled)
                .accessibilityIdentifier("syncPlay.queue.repeat")
                #if os(tvOS)
                .focused($queueFocus, equals: .repeatMode)
                #endif
                Toggle("Shuffle", isOn: Binding(
                    get: { coordinator.queue?.shuffleMode == .shuffled },
                    set: { changeQueueMode(.shuffle($0 ? .shuffled : .sorted)) }
                ))
                .disabled(queueModeControlsDisabled)
                .accessibilityIdentifier("syncPlay.queue.shuffle")
                #if os(tvOS)
                .focused($queueFocus, equals: .shuffle)
                #endif
                Toggle("Don’t Wait for This Device", isOn: Binding(
                    get: { coordinator.ignoreWait },
                    set: { send(.ignoreWait($0)) }
                ))
                .disabled(coordinator.changingIgnoreWait)
                .accessibilityIdentifier("syncPlay.queue.ignoreWait")
                #if os(tvOS)
                .focused($queueFocus, equals: .ignoreWait)
                #endif
                #if os(iOS)
                if usesConfirmedQueueModes {
                    if coordinator.changingQueueMode {
                        ProgressView { Text("Updating...") }
                            .accessibilityIdentifier("syncPlay.queue.modeUpdating")
                    }
                    if let queueModeError {
                        Text(queueModeError)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("syncPlay.queue.modeError")
                    }
                }
                #endif
            }
            Section {
                #if !os(tvOS)
                queueEditStatus
                #endif
                if let queue = coordinator.queue, !queue.items.isEmpty {
                    ForEach(Array(queue.items.enumerated()), id: \.element.id) { index, item in
                        queueRow(item, index: index, queue: queue)
                    }
                    Button("Clear Queue", systemImage: "trash", role: .destructive) {
                        if !coordinator.editingUpcomingOccurrence { confirmsClear = true }
                    }
                        .accessibilityIdentifier("syncPlay.queue.clear")
                        #if os(tvOS)
                        .focused($queueFocus, equals: .clear)
                        #endif
                } else {
                    Text("The group queue is empty.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Items")
                    #if os(tvOS)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .trailing) {
                        if close != nil {
                            queueEditStatus
                                .font(.footnote)
                                .controlSize(.small)
                                .padding(.leading, 120)
                        }
                    }
                    #endif
            }
            #if os(iOS)
            .disabled(usesConfirmedQueueModes && coordinator.changingQueueMode)
            #endif
        }
        #if os(iOS)
        .onChange(of: coordinator.group?.id) { queueModeError = nil }
        #endif
        #if os(tvOS)
        .onChange(of: queueFocus) { _, focus in
            if let focus, let editFocus, focus != .options(editFocus.occurrence),
               coordinator.queue?.items == editFocus.originalItems {
                self.editFocus?.leftOrigin = true
            }
        }
        .onDisappear { editFocus = nil }
        #else
        .disabled(coordinator.editingUpcomingOccurrence)
        #endif
        .navigationTitle("Group Queue")
        .toolbar {
            if let close {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: close)
                        #if os(tvOS)
                        .focused($queueFocus, equals: .done)
                        #endif
                }
            }
        }
        .task(id: coordinator.queue?.items) { await coordinator.loadQueueTitles() }
        .confirmationDialog("Clear the group queue?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Keep Current Item") { send(.remove([], clear: true, clearPlayingItem: false)) }
            Button("Clear All Items", role: .destructive) { send(.remove([], clear: true, clearPlayingItem: true)) }
        }
    }

    @ViewBuilder
    private var queueEditStatus: some View {
        if coordinator.editingUpcomingOccurrence {
            ProgressView { Text("Updating...") }
                .accessibilityIdentifier("syncPlay.queue.updating")
        }
        if let editError {
            Text(editError)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("syncPlay.queue.editError")
        }
    }

    @ViewBuilder
    private func queueRow(_ item: SyncPlayQueueItem, index: Int, queue: SyncPlayQueue) -> some View {
        let title = coordinator.queueTitles[item.itemID] ?? "Item \(index + 1)"
        let current = queue.currentItem?.id == item.id
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            numberedQueueRow(item, title: title, index: index, queue: queue)
        } else {
            standardQueueRow(item, title: title, current: current, index: index, count: queue.items.count)
        }
        #elseif os(tvOS)
        if close != nil {
            numberedQueueRow(item, title: title, index: index, queue: queue)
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

    #if os(iOS) || os(tvOS)
    private func numberedQueueRow(_ item: SyncPlayQueueItem, title: String, index: Int, queue: SyncPlayQueue) -> some View {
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
            #if os(tvOS)
            .focused($queueFocus, equals: .item(item.id))
            #else
            .contextMenu {
                queueActions(index: index, count: queue.items.count) { edit($0, item: item, index: index, queue: queue) }
            }
            #endif

            Menu {
                queueActions(index: index, count: queue.items.count) { edit($0, item: item, index: index, queue: queue) }
                    .disabled(coordinator.editingUpcomingOccurrence)
            } label: {
                Label("More Options", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .accessibilityIdentifier("syncPlay.queue.options.\(item.id)")
            #if os(tvOS)
            .focused($queueFocus, equals: .options(item.id))
            #endif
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
        #if os(tvOS)
        let groupID = coordinator.group?.id
        let selectionID = coordinator.selection?.id
        if queueFocus == .options(item.id) || queueFocus == .item(item.id) || queueFocus == nil {
            editFocus = EditFocus(occurrence: item.id, originalItems: queue.items)
        }
        #endif
        Task {
            editError = nil
            do {
                try await coordinator.editUpcomingOccurrence(item.id, edit: action)
            } catch is CancellationError {
            } catch {
                editError = error.localizedDescription
            }
            #if os(tvOS)
            // Only keep the edit's focus while the viewer is still on that occurrence.
            await Task.yield()
            if let editFocus, editFocus.occurrence == item.id, !editFocus.leftOrigin,
               coordinator.group?.id == groupID, coordinator.selection?.id == selectionID,
               let items = coordinator.queue?.items, !items.isEmpty {
                let destination = items.first { $0.id == item.id } ?? items[min(index, items.count - 1)]
                queueFocus = .options(destination.id)
            }
            if editFocus?.occurrence == item.id { editFocus = nil }
            #endif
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

    private func changeQueueMode(_ change: SyncPlayCoordinator.QueueModeChange) {
        #if os(iOS)
        if usesConfirmedQueueModes {
            guard coordinator.canChangeQueueMode, let scope = coordinator.queueModeScope,
                  let queue = coordinator.queue, !change.matches(queue) else { return }
            Task {
                guard coordinator.queueModeScope == scope else { return }
                queueModeError = nil
                do {
                    try await coordinator.changeQueueMode(change, scope: scope)
                } catch is CancellationError {
                } catch {
                    queueModeError = error.localizedDescription
                }
            }
            return
        }
        #endif
        send(change.request)
    }

    private func send(_ action: SyncPlayRequest) {
        guard !coordinator.editingUpcomingOccurrence else { return }
        Task { await coordinator.perform(action) }
    }
}
