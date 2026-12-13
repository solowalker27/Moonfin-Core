import SwiftUI

struct AchievementMessagesInbox: Sendable {
    let id: UUID
    let threads: [AchievementMessageThread]
    let names: [String: String]
    let blocked: AchievementBlockedUsers?

    init(id: UUID = UUID(), threads: [AchievementMessageThread], names: [String: String], blocked: AchievementBlockedUsers?) {
        self.id = id
        self.threads = threads
        self.names = names
        self.blocked = blocked
    }

    static func names(from directory: AchievementFriendDirectory?, excluding userID: String) -> [String: String] {
        let owner = AchievementFriendRequest.key(for: userID)
        return Dictionary(uniqueKeysWithValues: (directory?.people ?? []).filter { $0.id != owner }.map { ($0.id, $0.name) })
    }

    func stillContains(_ thread: AchievementMessageThread) -> Bool {
        threads.contains { $0.id == thread.id && $0.kind == thread.kind && $0.knowsParticipants
            && Set($0.participantIDs) == Set(thread.participantIDs) && $0.directPartnerID == thread.directPartnerID }
    }

    func name(for id: String) -> String? {
        guard blocked?.contains(id) == false else { return nil }
        return names[id]
    }

    func directName(of thread: AchievementMessageThread) -> String? { thread.directPartnerID.flatMap(name(for:)) }

    func canOpen(_ thread: AchievementMessageThread) -> Bool {
        if thread.kind == .dm { return directName(of: thread) != nil }
        return thread.knowsParticipants
    }

    func showsPreview(for thread: AchievementMessageThread) -> Bool {
        if thread.kind == .dm { return directName(of: thread) != nil }
        return thread.lastFromMe || (thread.knowsParticipants && !thread.participantIDs.isEmpty
            && thread.participantIDs.allSatisfy { name(for: $0) != nil })
    }
}

@MainActor
@Observable
final class AchievementMessagesState {
    private(set) var inbox: AchievementMessagesInbox?
    private(set) var hasLoaded = false
    private var requestID: UUID?
    private var unlistedDirect: AchievementMessageThread?

    func load(client: AchievementsClient, configuration: AchievementConfiguration, whileCurrent: () -> Bool) async {
        guard configuration.showsFriends, whileCurrent(), !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
        unlistedDirect = nil
        let listed = await client.messageThreads()
        guard requestID == id, whileCurrent(), !Task.isCancelled else { return }
        guard let listed else {
            inbox = nil
            hasLoaded = true
            return
        }
        if listed.threads.isEmpty {
            inbox = AchievementMessagesInbox(threads: [], names: [:], blocked: nil)
        } else {
            async let directoryRequest = client.friendDirectory()
            async let blockedRequest = client.blockedUsers()
            let (directory, blocked) = await (directoryRequest, blockedRequest)
            guard requestID == id, whileCurrent(), !Task.isCancelled else { return }
            let names = AchievementMessagesInbox.names(from: directory, excluding: client.server.session.userID)
            inbox = AchievementMessagesInbox(threads: listed.threads, names: names, blocked: blocked)
        }
        hasLoaded = true
    }

    func installGroupInbox(_ inbox: AchievementMessagesInbox) {
        requestID = nil
        self.inbox = inbox
        hasLoaded = true
    }

    func installDirectInbox(_ inbox: AchievementMessagesInbox, unlisted: AchievementMessageThread?) {
        requestID = nil
        self.inbox = inbox
        unlistedDirect = unlisted
        hasLoaded = true
    }

    func updateSummaries(from latest: AchievementMessageThreadList?, for inboxID: UUID, visibility: AchievementMessagesInbox,
                         verifiedEmptyThread: AchievementMessageThread? = nil) {
        guard let inbox, inbox.id == inboxID else { return }
        var threads = latest?.threads ?? inbox.threads
        if let thread = verifiedEmptyThread, inbox.stillContains(thread), visibility.canOpen(thread) {
            let empty = AchievementMessageThread(clearedHistoryOf: thread)
            if latest == nil, let index = threads.firstIndex(where: { $0.id == thread.id }) {
                threads[index] = empty
            } else if let partner = thread.directPartnerID, latest?.canLocateDirects == true,
                      !threads.contains(where: { $0.id == thread.id || $0.directPartnerID == partner }) {
                unlistedDirect = empty
            }
        }
        // Jellyfin omits empty DMs from the inbox. An independently verified
        // direct destination stays open until it has a message or the inbox reloads.
        if let latest, let unlistedDirect {
            if latest.canLocateDirects && !threads.contains(where: {
                $0.id == unlistedDirect.id || $0.directPartnerID == unlistedDirect.directPartnerID
            }) {
                threads.append(unlistedDirect)
            } else {
                self.unlistedDirect = nil
            }
        }
        self.inbox = AchievementMessagesInbox(id: inbox.id, threads: threads, names: visibility.names, blocked: visibility.blocked)
    }
}

@MainActor
@Observable
final class AchievementMessageDetailsState {
    private(set) var conversation: AchievementMessageConversation?
    private(set) var hasLoaded = false
    private var requestID: UUID?

    func adopt(_ conversation: AchievementMessageConversation, for thread: AchievementMessageThread, viewer: String) {
        guard conversation.matches(thread, viewer: viewer) else { return }
        self.conversation = conversation
    }

    func load(_ thread: AchievementMessageThread, viewer: String, whileCurrent: () -> Bool,
              fetch: () async -> AchievementMessageConversation?) async {
        guard whileCurrent(), !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
        conversation = nil
        hasLoaded = false
        let fresh = await fetch()
        guard requestID == id, whileCurrent(), !Task.isCancelled else { return }
        conversation = fresh.flatMap { $0.matches(thread, viewer: viewer) ? $0 : nil }
        hasLoaded = true
    }
}

struct AchievementMessagesView: View {
    let client: AchievementsClient
    let configuration: AchievementConfiguration
    let profileScope: AchievementProfileScope
    let delivery: AchievementMessageDeliveryState
    let groupCreation: AchievementGroupCreationState
    let groupInfo: AchievementGroupInfoState
    let blockState: AchievementFriendsState
    @Environment(Accounts.self) private var accounts
    @State private var state = AchievementMessagesState()
    @State private var opensNewGroup = false

    var body: some View {
        Group {
            if !allowsProfile {
                ContentUnavailableView("Messages Unavailable", systemImage: "bubble.left.and.bubble.right")
            } else if let inbox = state.inbox {
                if inbox.threads.isEmpty {
                    ContentUnavailableView("No messages yet.", systemImage: "bubble.left.and.bubble.right")
                        .refreshable { await load() }
                } else {
                    List(inbox.threads) { thread in
                        if inbox.canOpen(thread) {
                            NavigationLink {
                                AchievementMessageDetailsView(client: client, profileScope: profileScope, configuration: configuration,
                                                              messages: state, inbox: inbox, thread: thread, delivery: delivery,
                                                              groupInfo: groupInfo, blockState: blockState)
                            } label: {
                                threadRow(thread, inbox: inbox)
                            }
                            .accessibilityIdentifier("achievements.messages.thread.\(thread.id)")
                        } else {
                            threadRow(thread, inbox: inbox)
                        }
                    }
                    .refreshable { await load() }
                }
            } else if state.hasLoaded {
                ContentUnavailableView {
                    Label("Messages Unavailable", systemImage: "bubble.left.and.bubble.right")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading Messages")
            }
        }
        .navigationTitle("Messages")
        .toolbar {
            if allowsProfile, state.inbox != nil {
                ToolbarItem {
                    Button("New Group", systemImage: "person.2.badge.plus") { opensNewGroup = true }
                        .accessibilityIdentifier("achievements.messages.newGroup")
                }
            }
        }
        .navigationDestination(isPresented: $opensNewGroup) {
            AchievementNewGroupView(client: client, configuration: configuration, profileScope: profileScope,
                                    creation: groupCreation, messages: state, delivery: delivery, groupInfo: groupInfo)
        }
        .task { if !state.hasLoaded { await load() } }
    }

    private var allowsProfile: Bool { configuration.showsFriends && profileScope.allows(in: accounts) }

    private func load() async {
        await state.load(client: client, configuration: configuration, whileCurrent: { allowsProfile })
    }

    private func threadRow(_ thread: AchievementMessageThread, inbox: AchievementMessagesInbox) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    inbox.title(of: thread)
                        .fontWeight(thread.unreadCount > 0 ? .semibold : .regular)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: thread.kind == .group ? "person.2" : "person.crop.circle")
                }
                if inbox.showsPreview(for: thread), let preview = thread.preview {
                    preview.lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let date = thread.lastAt {
                Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
            }
            if thread.unreadCount > 0 {
                Text("\(thread.unreadCount)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .accessibilityLabel("\(thread.unreadCount) unread")
            }
        }
    }
}

struct AchievementMessageDetailsView: View {
    let client: AchievementsClient
    let profileScope: AchievementProfileScope
    let configuration: AchievementConfiguration
    let messages: AchievementMessagesState
    let inbox: AchievementMessagesInbox
    let thread: AchievementMessageThread
    let delivery: AchievementMessageDeliveryState
    var groupInfo: AchievementGroupInfoState? = nil
    var blockState: AchievementFriendsState? = nil
    @Environment(Accounts.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @State private var state = AchievementMessageDetailsState()
    @State private var confirmsHistory = false
    @State private var opensHistory = false
    @State private var adoptedThread: AchievementMessageThread?
    @State private var opensGroupInfo = false
    @State private var exitsDetails = false

    private var selectedThread: AchievementMessageThread { adoptedThread ?? thread }

    var body: some View {
        Group {
            if let currentInbox, state.conversation != nil {
                let latestThread = currentInbox.threads.first { $0.id == selectedThread.id } ?? selectedThread
                List {
                    Section {
                        LabeledContent("Unread", value: unreadCount.formatted())
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("achievements.messages.unread")
                        if let date = latestThread.lastAt {
                            LabeledContent("Last Message") { Text(date, style: .relative) }
                        }
                    }
                    Section {
                        Button("Open History and Mark as Read") { confirmsHistory = true }
                            .accessibilityIdentifier("achievements.messages.openHistory")
                    }
                    if selectedThread.kind == .group, groupInfo != nil {
                        Section {
                            Button("Group Info") { opensGroupInfo = true }
                                .accessibilityIdentifier("achievements.messages.groupInfo")
                        }
                    }
                    if currentInbox.showsPreview(for: latestThread), let preview = latestThread.preview {
                        Section("Latest Preview") { preview }
                    }
                    if !selectedThread.participantIDs.isEmpty {
                        Section("Participants") {
                            ForEach(selectedThread.participantIDs, id: \.self) { id in
                                if let name = currentInbox.name(for: id) {
                                    Text(name)
                                } else if currentInbox.blocked?.contains(id) == true {
                                    Text("Blocked account")
                                } else {
                                    Text("Unknown participant")
                                }
                            }
                        }
                    }
                }
            } else if !allowsThread {
                ContentUnavailableView("Thread Details Unavailable", systemImage: "bubble.left.and.bubble.right")
            } else if state.hasLoaded {
                ContentUnavailableView {
                    Label("Thread Details Unavailable", systemImage: "bubble.left.and.bubble.right")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading Thread Details")
            }
        }
        .navigationTitle(title)
        .task { await load() }
        .onAppear {
            if exitsDetails {
                exitsDetails = false
                dismiss()
            }
        }
        .alert("Open history and mark as read?", isPresented: $confirmsHistory) {
            Button("Open History") { if allowsThread, state.conversation != nil { opensHistory = true } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Jellyfin marks unread messages in this conversation as read when you open the history.")
        }
        .navigationDestination(isPresented: $opensGroupInfo) {
            if let groupInfo {
                AchievementGroupInfoView(client: client, configuration: configuration, profileScope: profileScope,
                                         thread: selectedThread, inboxID: inbox.id, messages: messages, groupInfo: groupInfo) { verified, updatedThread in
                    if let updatedThread { adoptedThread = updatedThread }
                    state.adopt(verified, for: updatedThread ?? selectedThread, viewer: profileScope.session.userID)
                } closeGroup: {
                    exitsDetails = true
                    opensGroupInfo = false
                }
            }
        }
        .navigationDestination(isPresented: $opensHistory) {
            AchievementConversationHistoryView(thread: selectedThread, inboxID: inbox.id, client: client,
                                               configuration: configuration, profileScope: profileScope, messages: messages,
                                               delivery: delivery, blockState: blockState) {
                exitsDetails = true
                opensHistory = false
            }
        }
    }

    private var title: Text {
        guard let currentInbox else { return Text("Messages") }
        if selectedThread.kind == .group, let conversation = state.conversation {
            if let title = conversation.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return Text(title)
            }
            return Text("Group chat")
        }
        return currentInbox.title(of: selectedThread)
    }

    private func load() async {
        await state.load(selectedThread, viewer: profileScope.session.userID, whileCurrent: { allowsThread }) {
            await client.messageConversation(selectedThread.id)
        }
    }

    private var unreadCount: Int {
        messages.inbox?.threads.first { $0.id == selectedThread.id }?.unreadCount ?? selectedThread.unreadCount
    }

    private var allowsThread: Bool { currentInbox != nil }

    private var currentInbox: AchievementMessagesInbox? {
        guard configuration.showsFriends, profileScope.allows(in: accounts), let latest = messages.inbox,
              latest.id == inbox.id, latest.stillContains(selectedThread), latest.canOpen(selectedThread) else { return nil }
        return latest
    }
}

private extension AchievementMessagesInbox {
    func title(of thread: AchievementMessageThread) -> Text {
        if thread.kind == .group { return thread.title.map { Text($0) } ?? Text("Group chat") }
        if let name = directName(of: thread) { return Text(name) }
        if let partner = thread.directPartnerID, blocked?.contains(partner) == true { return Text("Blocked account") }
        return Text("Unknown participant")
    }
}

private extension AchievementMessageThread {
    var preview: Text? {
        let content: Text
        if hasAttachment && (lastMessage.isEmpty || lastMessage == "[image]") {
            content = Text("Photo")
        } else if hasItem && (lastMessage.isEmpty || lastMessage == "[recommendation]") {
            content = Text("Recommendation")
        } else if !lastMessage.isEmpty {
            content = Text(lastMessage)
        } else {
            return nil
        }
        return lastFromMe ? Text("You: \(content)") : content
    }
}
