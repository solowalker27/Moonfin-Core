import SwiftUI

struct AchievementMessagesInbox: Sendable {
    let id = UUID()
    let threads: [AchievementMessageThread]
    let names: [String: String]
    let blocked: AchievementBlockedUsers?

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

    func load(client: AchievementsClient, configuration: AchievementConfiguration, whileCurrent: () -> Bool) async {
        guard configuration.showsFriends, whileCurrent(), !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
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
            let viewer = AchievementFriendRequest.key(for: client.server.session.userID)
            let names = Dictionary(uniqueKeysWithValues: (directory?.people ?? []).filter { $0.id != viewer }.map { ($0.id, $0.name) })
            inbox = AchievementMessagesInbox(threads: listed.threads, names: names, blocked: blocked)
        }
        hasLoaded = true
    }
}

@MainActor
@Observable
final class AchievementMessageDetailsState {
    private(set) var conversation: AchievementMessageConversation?
    private(set) var hasLoaded = false
    private var requestID: UUID?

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
    @Environment(Accounts.self) private var accounts
    @State private var state = AchievementMessagesState()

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
                                                              messages: state, inbox: inbox, thread: thread)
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

private struct AchievementMessageDetailsView: View {
    let client: AchievementsClient
    let profileScope: AchievementProfileScope
    let configuration: AchievementConfiguration
    let messages: AchievementMessagesState
    let inbox: AchievementMessagesInbox
    let thread: AchievementMessageThread
    @Environment(Accounts.self) private var accounts
    @State private var state = AchievementMessageDetailsState()

    var body: some View {
        Group {
            if !allowsThread {
                ContentUnavailableView("Thread Details Unavailable", systemImage: "bubble.left.and.bubble.right")
            } else if state.conversation != nil {
                List {
                    Section {
                        LabeledContent("Unread", value: thread.unreadCount.formatted())
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("achievements.messages.unread")
                        if let date = thread.lastAt {
                            LabeledContent("Last Message") { Text(date, style: .relative) }
                        }
                    }
                    if inbox.showsPreview(for: thread), let preview = thread.preview {
                        Section("Latest Preview") { preview }
                    }
                    if !thread.participantIDs.isEmpty {
                        Section("Participants") {
                            ForEach(thread.participantIDs, id: \.self) { id in
                                if let name = inbox.name(for: id) {
                                    Text(name)
                                } else if inbox.blocked?.contains(id) == true {
                                    Text("Blocked account")
                                } else {
                                    Text("Unknown participant")
                                }
                            }
                        }
                    }
                }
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
    }

    private var title: Text {
        guard allowsThread else { return Text("Messages") }
        if thread.kind == .group, let title = state.conversation?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return Text(title)
        }
        return inbox.title(of: thread)
    }

    private func load() async {
        await state.load(thread, viewer: profileScope.session.userID, whileCurrent: { allowsThread }) {
            await client.messageConversation(thread.id)
        }
    }

    private var allowsThread: Bool {
        configuration.showsFriends && profileScope.allows(in: accounts) && messages.inbox?.id == inbox.id && inbox.canOpen(thread)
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
