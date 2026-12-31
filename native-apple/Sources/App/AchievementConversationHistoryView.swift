import SwiftUI

struct AchievementHistoryRow: Identifiable, Sendable {
    enum Author: Equatable, Sendable { case you, participant(String), blocked, unknown }
    enum Content: Equatable, Sendable { case text(String), photo, recommendation, hidden, empty }

    let message: AchievementConversationMessage
    let author: Author
    let content: Content
    let photo: AchievementChatPhoto?

    var id: String { message.id }

    init(message: AchievementConversationMessage, viewer: String, thread: AchievementMessageThread,
         visibility: AchievementMessagesInbox) {
        self.message = message
        if message.senderID == viewer {
            author = .you
        } else if visibility.blocked?.contains(message.senderID) == true {
            author = .blocked
        } else if thread.participantIDs.contains(message.senderID), let name = visibility.name(for: message.senderID) {
            author = .participant(name)
        } else {
            author = .unknown
        }
        switch author {
        case .blocked, .unknown:
            content = .hidden
            photo = nil
        case .you, .participant:
            photo = message.attachmentID.map {
                AchievementChatPhoto(messageID: message.id, conversationID: message.threadID,
                                     senderID: message.senderID, attachmentID: $0)
            }
            if !message.text.isEmpty { content = .text(message.text) }
            else if photo != nil { content = .photo }
            else if message.hasRecommendation { content = .recommendation }
            else { content = .empty }
        }
    }
}

@MainActor
@Observable
final class AchievementConversationHistoryState {
    static let initialLimit = 200
    static let maximumLimit = 500
    static let foregroundRefreshInterval: Duration = .seconds(6)

    var editing: AchievementConversationMessage?
    var pendingDeletion: AchievementConversationMessage?
    var clearConfirmationID: UUID?
    private(set) var rows: [AchievementHistoryRow] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var loadFailed = false
    private(set) var loadedLimit = initialLimit
    private var serverCount = 0
    private var visibility: AchievementMessagesInbox?
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var revision = UUID()

    var canLoadEarlier: Bool { hasLoaded && serverCount >= loadedLimit && loadedLimit < Self.maximumLimit }
    var nextLimit: Int { min(loadedLimit + 100, Self.maximumLimit) }

    func load(_ thread: AchievementMessageThread, inboxID: UUID, client: AchievementsClient,
              messages: AchievementMessagesState, limit: Int, whileCurrent: () -> Bool) async {
        guard !isLoading, whileCurrent(), !Task.isCancelled, messages.inbox?.id == inboxID,
              messages.inbox?.stillContains(thread) == true else { return }
        isLoading = true
        revision = UUID()
        loadFailed = false
        defer { isLoading = false }
        let userID = client.server.session.userID
        let membership = await client.messageConversation(thread.id)
        guard whileCurrent(), !Task.isCancelled else { return }
        guard membership?.matches(thread, viewer: userID) == true else {
            invalidateHistory()
            return
        }
        async let blockedRequest = client.blockedUsers()
        async let directoryRequest = client.friendDirectory()
        let (blocked, directory) = await (blockedRequest, directoryRequest)
        guard whileCurrent(), !Task.isCancelled else { return }
        let currentVisibility = AchievementMessagesInbox(threads: [thread],
            names: AchievementMessagesInbox.names(from: directory, excluding: userID), blocked: blocked)
        messages.updateSummaries(from: nil, for: inboxID, visibility: currentVisibility)
        guard let blocked, currentVisibility.canOpen(thread) else {
            invalidateHistory()
            return
        }
        if visibility?.names != currentVisibility.names || visibility?.blocked?.ids != blocked.ids {
            rows = []
            serverCount = 0
        }
        visibility = currentVisibility

        let page = await client.messageHistory(thread.id, limit: limit)
        guard whileCurrent(), !Task.isCancelled else { return }
        // The history request can mark messages read even if the response is
        // incomplete. Use the inbox endpoint for the resulting counts.
        let latest = await client.messageThreads()
        guard whileCurrent(), !Task.isCancelled else { return }
        messages.updateSummaries(from: latest, for: inboxID, visibility: currentVisibility)
        guard whileCurrent(), !Task.isCancelled else { return }
        guard let page else {
            hasLoaded = true
            loadFailed = true
            return
        }
        replacePage(page, in: thread, viewer: userID, currentInbox: currentVisibility)
        loadedLimit = limit
        hasLoaded = true
    }

    func refresh(_ thread: AchievementMessageThread, inboxID: UUID, client: AchievementsClient,
                 messages: AchievementMessagesState, whileCurrent: () -> Bool) async {
        let startingRevision = revision
        func current() -> Bool {
            hasLoaded && !loadFailed && !isLoading && revision == startingRevision && whileCurrent() && !Task.isCancelled
                && messages.inbox?.id == inboxID && messages.inbox?.stillContains(thread) == true
                && messages.inbox?.canOpen(thread) == true
        }

        guard !isRefreshing, current() else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let viewer = client.server.session.userID
        guard let membership = await client.messageConversation(thread.id), current() else { return }
        guard membership.matches(thread, viewer: viewer) else {
            invalidateHistory()
            return
        }

        async let blockedRequest = client.blockedUsers()
        async let directoryRequest = client.friendDirectory()
        let (blocked, directory) = await (blockedRequest, directoryRequest)
        guard current(), let blocked, let directory else { return }
        let currentVisibility = AchievementMessagesInbox(threads: [thread],
            names: AchievementMessagesInbox.names(from: directory, excluding: viewer), blocked: blocked)
        guard currentVisibility.canOpen(thread) else {
            messages.updateSummaries(from: nil, for: inboxID, visibility: currentVisibility)
            invalidateHistory()
            return
        }

        guard let page = await client.messageHistory(thread.id, limit: loadedLimit), current(),
              page.serverCount == page.messages.count,
              page.messages.allSatisfy({ $0.threadID == thread.id }) else { return }
        let previousLast = rows.last?.message
        let latestLast = page.messages.last
        let previewChanged = switch (previousLast, latestLast) {
        case (.none, .none): false
        case (.some(let previous), .some(let latest)): !latest.matchesHistorySnapshot(previous)
        default: true
        }
        let unread = messages.inbox?.threads.first(where: { $0.id == thread.id })?.unreadCount ?? 0
        let latest = previewChanged || unread > 0 ? await client.messageThreads() : nil
        guard current() else { return }
        messages.updateSummaries(from: latest, for: inboxID, visibility: currentVisibility,
                                  verifiedEmptyThread: page.serverCount == 0 ? thread : nil)
        guard current() else { return }
        replacePage(page, in: thread, viewer: viewer, currentInbox: currentVisibility)
    }

    func appendConfirmed(_ message: AchievementConversationMessage, to thread: AchievementMessageThread,
                         viewer: String, currentInbox: AchievementMessagesInbox) {
        guard hasLoaded, message.threadID == thread.id, !rows.contains(where: { $0.id == message.id }) else { return }
        rows.append(AchievementHistoryRow(message: message, viewer: AchievementFriendRequest.key(for: viewer),
                                          thread: thread, visibility: currentInbox))
        revision = UUID()
    }

    func replaceEdited(_ updated: AchievementConversationMessage, original: AchievementConversationMessage,
                       in thread: AchievementMessageThread, viewer: String, currentInbox: AchievementMessagesInbox) {
        guard updated.text != original.text, updated.confirmsEdit(of: original, text: updated.text),
              let index = rows.firstIndex(where: { $0.message.matchesHistorySnapshot(original) }) else { return }
        rows[index] = AchievementHistoryRow(message: updated, viewer: AchievementFriendRequest.key(for: viewer),
                                            thread: thread, visibility: currentInbox)
        revision = UUID()
    }

    func replacePage(_ page: AchievementConversationMessages, in thread: AchievementMessageThread,
                     viewer: String, currentInbox: AchievementMessagesInbox) {
        let viewer = AchievementFriendRequest.key(for: viewer)
        visibility = currentInbox
        rows = page.messages.filter { $0.threadID == thread.id }.map {
            AchievementHistoryRow(message: $0, viewer: viewer, thread: thread, visibility: currentInbox)
        }
        serverCount = page.serverCount
        revision = UUID()
    }

    func photo(_ photo: AchievementChatPhoto, in thread: AchievementMessageThread, inboxID: UUID,
               client: AchievementsClient, messages: AchievementMessagesState,
               whileCurrent: () -> Bool) async -> AchievementChatPhotoPresentation? {
        func current() -> Bool {
            whileCurrent() && !Task.isCancelled && rows.contains { $0.photo == photo }
                && messages.inbox?.id == inboxID && messages.inbox?.stillContains(thread) == true
                && messages.inbox?.canOpen(thread) == true
        }
        let userID = client.server.session.userID
        let viewer = AchievementFriendRequest.key(for: userID)
        guard photo.conversationID == thread.id, current(),
              let conversation = await client.messageConversation(thread.id), current(),
              conversation.matches(thread, viewer: userID) else { return nil }
        async let blockedRequest = client.blockedUsers()
        async let directoryRequest = client.friendDirectory()
        let (blocked, directory) = await (blockedRequest, directoryRequest)
        guard current(), let blocked, !blocked.contains(photo.senderID) else { return nil }
        let names = AchievementMessagesInbox.names(from: directory, excluding: userID)
        guard photo.senderID == viewer || (thread.participantIDs.contains(photo.senderID) && names[photo.senderID] != nil),
              let image = await client.messageAttachment(photo.attachmentID), current() else { return nil }
        return image
    }

    private func invalidateHistory() {
        revision = UUID()
        rows = []
        serverCount = 0
        hasLoaded = true
        loadFailed = true
        visibility = nil
    }
}

struct AchievementConversationHistoryView: View {
    let thread: AchievementMessageThread
    let inboxID: UUID
    let client: AchievementsClient
    let configuration: AchievementConfiguration
    let profileScope: AchievementProfileScope
    let messages: AchievementMessagesState
    let delivery: AchievementMessageDeliveryState
    let blockState: AchievementFriendsState?
    let closeConversation: () -> Void
    @Environment(Accounts.self) private var accounts
    @Environment(\.scenePhase) private var scenePhase
    @State private var state = AchievementConversationHistoryState()
    @State private var open = true
    @State private var selectedPhoto: AchievementChatPhoto?
    @State private var confirmsDeletion = false
    @State private var confirmsClear = false
    @State private var blockSelection: AchievementBlockChange?
    @State private var blockRunning = false
    @State private var blockNotice: BlockNotice?

    private enum BlockNotice {
        case unavailable
        case notBlocked
    }
    @State private var didBegin = false
    @State private var refreshOnReturn = false
    @State private var attemptedLimit = AchievementConversationHistoryState.initialLimit
    @State private var scrollTarget: String?
    @State private var scrollAnchor: UnitPoint = .bottom

    var body: some View {
        @Bindable var state = state
        Group {
            if !allowsHistory {
                ContentUnavailableView("History Unavailable", systemImage: "text.bubble")
            } else if blockRunning {
                ProgressView("Checking Block Status")
            } else if isBlockUnconfirmed, let target = directBlockTarget {
                ContentUnavailableView {
                    Label("Block Status Unconfirmed", systemImage: "hand.raised.slash")
                } description: {
                    Text("Check whether Jellyfin blocked this account before continuing.")
                } actions: {
                    Button("Check Block Status") { actOnBlock(target, checking: true) }
                        .accessibilityIdentifier("achievements.messages.checkDirectBlock")
                }
            } else if !state.rows.isEmpty {
                ScrollViewReader { proxy in
                    List {
                        ForEach(state.rows) { row in
                            messageRow(row).id(row.id)
                        }
                        if state.isLoading {
                            ProgressView("Loading History")
                        } else if state.loadFailed {
                            Button("Try Again") { Task { await load(limit: attemptedLimit) } }
                        }
                    }
                    .onChange(of: scrollTarget, initial: true) { _, target in
                        if let target { proxy.scrollTo(target, anchor: scrollAnchor) }
                    }
                }
            } else if state.isLoading {
                ProgressView("Loading History")
            } else if state.hasLoaded && !state.loadFailed {
                ContentUnavailableView("No messages yet.", systemImage: "text.bubble")
            } else {
                ContentUnavailableView {
                    Label("History Unavailable", systemImage: "text.bubble")
                } actions: {
                    Button("Try Again") { Task { await load(limit: attemptedLimit) } }
                }
            }
        }
        .navigationTitle("History")
        #if os(iOS)
        .modifier(AchievementOpenThreadScope(threadID: thread.id, profile: profileScope))
        #endif
        .toolbar {
            if allowsHistory, state.canLoadEarlier, !blockRunning, !isBlockUnconfirmed {
                ToolbarItem {
                    Button("Load Earlier Messages", systemImage: "clock.arrow.circlepath") {
                        Task { await load(limit: state.nextLimit) }
                    }
                    .disabled(state.isLoading || delivery.isSending || scenePhase != .active)
                    .accessibilityIdentifier("achievements.messages.loadEarlier")
                }
            }
            if allowsHistory, state.hasLoaded, !state.loadFailed, !blockRunning, !isBlockUnconfirmed {
                ToolbarItem {
                    Menu("Conversation Actions", systemImage: "ellipsis.circle") {
                        Button("Clear Conversation", systemImage: "trash", role: .destructive) {
                            state.clearConfirmationID = UUID()
                            confirmsClear = true
                        }
                        .disabled(!canClear || scenePhase != .active)
                        if let target = directBlockTarget, let blockState {
                            Button("Block", systemImage: "hand.raised.slash", role: .destructive) {
                                blockSelection = .direct(target)
                            }
                            .disabled(scenePhase != .active || delivery.isSending || blockState.isUpdating
                                      || blockState.needsBlockRefresh || blockState.privacy.needsRefresh)
                            .accessibilityIdentifier("achievements.messages.blockDirectParticipant")
                        }
                    }
                    .accessibilityIdentifier("achievements.messages.historyActions")
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if allowsHistory, let blockNotice, !blockRunning, !isBlockUnconfirmed {
                Group {
                    switch blockNotice {
                    case .unavailable: Text("This conversation could not be verified.")
                    case .notBlocked: Text("Jellyfin shows this account is still unblocked.")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
            }
            if allowsHistory, !delivery.isSending, let issue = delivery.clearIssue(for: thread.id) {
                Group {
                    switch issue {
                    case .changed: Text("The conversation or its history has changed.")
                    case .refused: Text("Conversation Couldn’t Be Cleared")
                    case .unconfirmed: Text("Conversation Clearing Unconfirmed")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
                .padding(.bottom, 6)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if allowsHistory, state.hasLoaded, !state.loadFailed {
                AchievementMessageComposer(delivery: delivery, threadID: thread.id, profileID: profileScope.session.accountID,
                                           canSend: !state.isLoading && scenePhase == .active && !blockRunning && !isBlockUnconfirmed) { text, confirmsRetry in
                    Task { await send(text, confirmsRetry: confirmsRetry) }
                } sendPhoto: { photo, caption in
                    Task { await sendPhoto(photo, caption: caption) }
                }
            }
        }
        .sheet(item: $selectedPhoto) { photo in
            NavigationStack {
                AchievementChatPhotoView(isCurrent: { canViewPhoto(photo) }) { whileCurrent in
                    await state.photo(photo, in: thread, inboxID: inboxID, client: client, messages: messages,
                                      whileCurrent: whileCurrent)
                }
                .id(photo)
            }
        }
        .sheet(item: $state.editing) { message in
            AchievementMessageEditSheet(message: message, delivery: delivery, profileID: profileScope.session.accountID) {
                state.editing?.id == message.id && canEdit(message)
            } save: { text in
                Task { await saveEdit(message, text: text) }
            }
        }
        .friendBlockAlert($blockSelection) { selection in
            if case .direct(let target) = selection { actOnBlock(target, checking: false) }
        }
        .alert("Delete Message?", isPresented: $confirmsDeletion, presenting: state.pendingDeletion) { message in
            Button("Delete for Everyone", role: .destructive) {
                Task { await deleteMessage(message) }
            }
            Button("Cancel", role: .cancel) { state.pendingDeletion = nil }
        } message: { message in
            if message.hasAttachment {
                Text("Delete this message and its attached photo for everyone?")
            } else {
                Text("Delete this message for everyone?")
            }
        }
        .alert("Clear Conversation?", isPresented: $confirmsClear, presenting: state.clearConfirmationID) { confirmation in
            Button("Clear for Everyone", role: .destructive) {
                Task { await clearConversation(confirmation) }
            }
            Button("Cancel", role: .cancel) { state.clearConfirmationID = nil }
        } message: { _ in
            Text("This deletes every message and attached photo for everyone in this conversation.")
        }
        .onChange(of: allowsHistory) { _, allowed in
            if !allowed {
                blockSelection = nil
                blockNotice = nil
                state.editing = nil
                state.pendingDeletion = nil
                state.clearConfirmationID = nil
                confirmsClear = false
            }
        }
        .onAppear { open = true }
        .onDisappear { open = false }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, open, state.hasLoaded { refreshOnReturn = true }
        }
        .task(id: canPollHistory) {
            await pollVisibleHistory()
        }
        .task {
            guard !didBegin else { return }
            didBegin = true
            await load(limit: AchievementConversationHistoryState.initialLimit)
        }
    }

    private var allowsHistory: Bool {
        configuration.showsFriends && profileScope.allows(in: accounts) && messages.inbox?.id == inboxID
            && messages.inbox?.stillContains(thread) == true && messages.inbox?.canOpen(thread) == true
    }

    private var canPollHistory: Bool {
        allowsHistory && open && scenePhase == .active && state.hasLoaded && !state.loadFailed
            && selectedPhoto == nil && state.editing == nil && state.pendingDeletion == nil
            && state.clearConfirmationID == nil && !confirmsDeletion && !confirmsClear
            && blockSelection == nil && !blockRunning && !isBlockUnconfirmed
    }

    private func pollVisibleHistory() async {
        guard canPollHistory else { return }
        if refreshOnReturn {
            refreshOnReturn = false
            await refreshVisibleHistory()
        }
        while canPollHistory && !Task.isCancelled {
            do {
                try await Task.sleep(for: AchievementConversationHistoryState.foregroundRefreshInterval)
            } catch {
                return
            }
            await refreshVisibleHistory()
        }
    }

    private func refreshVisibleHistory() async {
        await state.refresh(thread, inboxID: inboxID, client: client, messages: messages,
                            whileCurrent: { canPollHistory && !delivery.isSending })
    }

    private var directBlockTarget: AchievementDirectBlock? {
        guard allowsHistory, let name = messages.inbox?.directName(of: thread) else { return nil }
        return AchievementDirectBlock(thread: thread, name: name)
    }

    private var isBlockUnconfirmed: Bool {
        guard let target = directBlockTarget else { return false }
        return blockState?.hasUnconfirmedDirectBlock(target) == true
    }

    private func actOnBlock(_ target: AchievementDirectBlock, checking: Bool) {
        guard let blockState, !blockRunning, blockTargetIsCurrent(target) else { return }
        blockRunning = true
        blockNotice = nil
        Task {
            defer { blockRunning = false }
            let result: AchievementDirectBlockResult
            if checking {
                result = await blockState.checkDirectBlock(target, client: client, configuration: configuration) {
                    blockTargetIsCurrent(target)
                }
            } else {
                result = await blockState.beginDirectBlock(target, client: client, configuration: configuration) {
                    blockTargetIsCurrent(target)
                }
            }
            guard blockTargetIsCurrent(target), !Task.isCancelled else { return }
            switch result {
            case .confirmed(let blocked):
                guard let inbox = messages.inbox else { return }
                let visibility = AchievementMessagesInbox(threads: inbox.threads, names: inbox.names, blocked: blocked)
                messages.updateSummaries(from: nil, for: inboxID, visibility: visibility)
                closeConversation()
            case .unconfirmed: break
            case .notBlocked: blockNotice = .notBlocked
            case .unavailable: blockNotice = .unavailable
            }
        }
    }

    private func blockTargetIsCurrent(_ target: AchievementDirectBlock) -> Bool {
        guard open, scenePhase == .active, state.hasLoaded, !state.loadFailed, !state.isLoading, !delivery.isSending,
              let current = directBlockTarget else { return false }
        return current.userID == target.userID && current.name == target.name
    }

    private func canViewPhoto(_ photo: AchievementChatPhoto) -> Bool {
        allowsHistory && state.rows.contains { $0.photo == photo }
    }

    private func load(limit: Int) async {
        attemptedLimit = limit
        let previousFirst = state.rows.first?.id
        await state.load(thread, inboxID: inboxID, client: client, messages: messages, limit: limit,
                         whileCurrent: { allowsHistory && open && scenePhase == .active })
        guard allowsHistory, !Task.isCancelled else { return }
        if let previousFirst, state.rows.contains(where: { $0.id == previousFirst }) {
            scrollAnchor = .top
            scrollTarget = previousFirst
        } else {
            scrollAnchor = .bottom
            scrollTarget = state.rows.last?.id
        }
    }

    private func send(_ text: String, confirmsRetry: Bool) async {
        guard !state.isLoading else { return }
        let entry = await delivery.send(thread, inboxID: inboxID, client: client, messages: messages,
                                        expectedText: text, allowingDuplicateRisk: confirmsRetry,
                                        whileCurrent: { allowsHistory && open && scenePhase == .active })
        publishConfirmed(entry)
    }

    private func sendPhoto(_ photo: AchievementOutgoingPhoto, caption: String) async {
        guard !state.isLoading else { return }
        let entry = await delivery.sendPhoto(photo, caption: caption, to: thread, inboxID: inboxID,
                                             client: client, messages: messages,
                                             whileCurrent: { allowsHistory && open && scenePhase == .active })
        publishConfirmed(entry)
    }

    private func publishConfirmed(_ entry: AchievementConversationMessage?) {
        guard let entry, allowsHistory, open, !Task.isCancelled, let inbox = messages.inbox else { return }
        state.appendConfirmed(entry, to: thread, viewer: profileScope.session.userID, currentInbox: inbox)
        scrollAnchor = .bottom
        scrollTarget = entry.id
    }

    private func showsOriginal(_ message: AchievementConversationMessage) -> Bool {
        allowsHistory && !state.isLoading && state.rows.contains { $0.message.matchesHistorySnapshot(message) }
    }

    private func canEdit(_ message: AchievementConversationMessage) -> Bool {
        showsOriginal(message) && message.canEdit(viewer: profileScope.session.userID, now: .now)
            && delivery.deleteIssue(for: message) != .unconfirmed
    }

    private func saveEdit(_ original: AchievementConversationMessage, text: String) async {
        func isCurrent() -> Bool {
            state.editing?.id == original.id && showsOriginal(original) && scenePhase != .background
        }
        guard isCurrent(), canEdit(original) else { return }
        let updated = await delivery.editMessage(original, replacement: text, in: thread, inboxID: inboxID,
                                                 limit: state.loadedLimit, client: client, messages: messages, whileCurrent: isCurrent)
        guard let updated, isCurrent(), !Task.isCancelled, let inbox = messages.inbox else { return }
        state.replaceEdited(updated, original: original, in: thread, viewer: profileScope.session.userID, currentInbox: inbox)
        state.editing = nil
    }

    private func canDelete(_ message: AchievementConversationMessage) -> Bool {
        showsOriginal(message) && message.canDelete(viewer: profileScope.session.userID)
            && delivery.deleteIssue(for: message) != .unconfirmed && delivery.editIssue(for: message) != .unconfirmed
    }

    private func deleteMessage(_ original: AchievementConversationMessage) async {
        func isCurrent() -> Bool {
            state.pendingDeletion?.id == original.id && showsOriginal(original) && scenePhase != .background
        }
        guard isCurrent(), canDelete(original), !delivery.isSending else { return }
        defer { if state.pendingDeletion?.id == original.id { state.pendingDeletion = nil } }
        let page = await delivery.deleteMessage(original, in: thread, inboxID: inboxID, limit: state.loadedLimit,
                                                client: client, messages: messages, whileCurrent: isCurrent)
        guard let page, isCurrent(), !Task.isCancelled, let inbox = messages.inbox else { return }
        state.replacePage(page, in: thread, viewer: profileScope.session.userID, currentInbox: inbox)
    }

    private var canClear: Bool {
        allowsHistory && state.hasLoaded && !state.loadFailed && !state.isLoading && !state.rows.isEmpty
            && !delivery.isSending && delivery.clearIssue(for: thread.id) != .unconfirmed
    }

    private func clearConversation(_ confirmation: UUID) async {
        func isCurrent() -> Bool {
            state.clearConfirmationID == confirmation && allowsHistory && state.hasLoaded && !state.loadFailed
                && !state.isLoading && scenePhase != .background
        }
        guard isCurrent(), canClear else { return }
        defer { if state.clearConfirmationID == confirmation { state.clearConfirmationID = nil } }
        let page = await delivery.clearConversation(thread, inboxID: inboxID, limit: state.loadedLimit,
                                                    client: client, messages: messages, whileCurrent: isCurrent)
        guard let page, isCurrent(), !Task.isCancelled, let inbox = messages.inbox else { return }
        state.replacePage(page, in: thread, viewer: profileScope.session.userID, currentInbox: inbox)
    }

    private func messageRow(_ row: AchievementHistoryRow) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                row.author.label.font(.subheadline.weight(.semibold))
                Spacer()
                if let date = row.message.sentAt {
                    Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if row.author != .blocked, row.author != .unknown, row.message.editedAt != nil {
                    Text("Edited").font(.caption).foregroundStyle(.secondary)
                }
                if row.author == .you {
                    Image(systemName: row.message.hasBeenSeen ? "checkmark.circle.fill" : "checkmark")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(row.message.hasBeenSeen ? Text("Seen") : Text("Sent"))
                        .accessibilityIdentifier("achievements.messages.receipt.\(row.id)")
                }
                if row.author == .you, canEdit(row.message) {
                    Button("Edit Message", systemImage: "pencil") { state.editing = row.message }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(delivery.isSending || scenePhase != .active)
                        .accessibilityIdentifier("achievements.messages.edit.\(row.id)")
                }
            }
            switch row.content {
            case .text(let message): Text(message)
            case .photo: EmptyView()
            case .recommendation: Label("Recommendation", systemImage: "film")
            case .hidden: Text("Message hidden").foregroundStyle(.secondary)
            case .empty: EmptyView()
            }
            if let photo = row.photo {
                Button("View Photo", systemImage: "photo") { selectedPhoto = photo }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("achievements.messages.photo.\(row.id)")
            }
            if row.author == .you, let issue = delivery.deleteIssue(for: row.message) {
                Group {
                    switch issue {
                    case .changed: Text("The message or conversation has changed.")
                    case .refused: Text("Message Couldn’t Be Deleted")
                    case .unconfirmed: Text("Message Deletion Unconfirmed")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if row.author == .you, canDelete(row.message) {
                Button("Delete Message", systemImage: "trash", role: .destructive) {
                    state.pendingDeletion = row.message
                    confirmsDeletion = true
                }
                .disabled(delivery.isSending || scenePhase != .active)
            }
        }
    }
}

private extension AchievementHistoryRow.Author {
    var label: Text {
        switch self {
        case .you: Text("You")
        case .participant(let name): Text(name)
        case .blocked: Text("Blocked account")
        case .unknown: Text("Unknown participant")
        }
    }
}


private struct AchievementMessageEditSheet: View {
    let message: AchievementConversationMessage
    let delivery: AchievementMessageDeliveryState
    let profileID: String
    let canEdit: () -> Bool
    let save: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var selectedText: String?
    @State private var confirmsEdit = false
    #if os(iOS)
    @State private var textSelection: TextSelection?
    @FocusState private var editorFocused: Bool
    #endif

    init(message: AchievementConversationMessage, delivery: AchievementMessageDeliveryState, profileID: String,
         canEdit: @escaping () -> Bool, save: @escaping (String) -> Void) {
        self.message = message
        self.delivery = delivery
        self.profileID = profileID
        self.canEdit = canEdit
        self.save = save
        _draft = State(initialValue: message.text)
    }

    private var replacement: String? {
        guard canEdit(), !delivery.isSending, let text = AchievementPlainText.normalized(draft),
              text != AchievementPlainText.normalized(message.text) else {
            return nil
        }
        switch delivery.editIssue(for: message) {
        case .changed, .unconfirmed: return nil
        case .refused, nil: return text
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    #if os(iOS)
                    TextField("Message", text: $draft, selection: $textSelection, axis: .vertical)
                        .lineLimit(3...6)
                        .focused($editorFocused)
                        .accessibilityIdentifier("achievements.messages.editField")
                    AchievementEmojiButton(text: $draft, selection: $textSelection, profileID: profileID,
                                           enabled: canEdit() && !delivery.isSending) {
                        editorFocused = false
                    }
                    #else
                    TextField("Message", text: $draft)
                        .accessibilityIdentifier("achievements.messages.editField")
                    #endif
                } footer: {
                    if let issue = delivery.editIssue(for: message) {
                        switch issue {
                        case .changed: Text("The message or conversation has changed.")
                        case .refused: Text("Message Couldn’t Be Edited")
                        case .unconfirmed: Text("Message Edit Unconfirmed")
                        }
                    } else if AchievementPlainText.caption(draft) == nil {
                        Text("Messages can be up to 1,000 characters.")
                    } else if delivery.isSending {
                        ProgressView("Saving Changes")
                    }
                }
                .disabled(delivery.isSending)
            }
            .navigationTitle("Edit Message")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(delivery.isSending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let replacement else { return }
                        selectedText = replacement
                        confirmsEdit = true
                    }
                    .disabled(replacement == nil)
                    .accessibilityIdentifier("achievements.messages.saveEdit")
                }
            }
            .alert("Save Changes?", isPresented: $confirmsEdit, presenting: selectedText) { text in
                Button("Save Changes") {
                    if replacement == text { save(text) }
                    selectedText = nil
                }
                Button("Cancel", role: .cancel) { selectedText = nil }
            } message: { _ in
                Text("Update this message in the current conversation?")
            }
        }
        .interactiveDismissDisabled(delivery.isSending)
    }
}
