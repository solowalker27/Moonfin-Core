import SwiftUI

enum AchievementGroupRenameReceipt: Sendable {
    case accepted, declined, uncertain
}

@MainActor
@Observable
final class AchievementGroupInfoState {
    enum Notice { case updated, changedElsewhere, unavailable, declined, checkingUnconfirmed }

    struct Snapshot {
        let conversation: AchievementMessageConversation
        let visibility: AchievementMessagesInbox
        var title: String { conversation.title ?? "" }
    }

    private var pendingTitles: [String: String] = [:]
    private var notices: [String: Notice] = [:]
    private(set) var isWorking = false

    func hasPendingRename(for id: String) -> Bool { pendingTitles[id] != nil }
    func notice(for id: String) -> Notice? { notices[id] }

    nonisolated static func normalized(_ title: String) -> String? {
        guard title.count <= AchievementGroupDraft.titleLimit else { return nil }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func load(_ thread: AchievementMessageThread, in inboxID: UUID, client: AchievementsClient,
              messages: AchievementMessagesState, whileCurrent: () -> Bool) async -> Snapshot? {
        guard thread.kind == .group, whileCurrent(), !Task.isCancelled, let inbox = messages.inbox,
              inbox.id == inboxID, inbox.stillContains(thread) else { return nil }
        let viewer = client.server.session.userID
        guard let group = await client.messageConversation(thread.id), whileCurrent(), !Task.isCancelled,
              group.matches(thread, viewer: viewer), group.participantIds.count == thread.participantIDs.count + 1 else { return nil }
        async let directory = client.friendDirectory()
        async let blocked = client.blockedUsers()
        let (people, blockList) = await (directory, blocked)
        guard whileCurrent(), !Task.isCancelled, messages.inbox?.id == inboxID,
              messages.inbox?.stillContains(thread) == true else { return nil }
        let names = AchievementMessagesInbox.names(from: people, excluding: viewer)
        return Snapshot(conversation: group,
                        visibility: AchievementMessagesInbox(id: inboxID, threads: [thread], names: names, blocked: blockList))
    }

    func rename(_ thread: AchievementMessageThread, in inboxID: UUID, from original: String, to draft: String,
                client: AchievementsClient, messages: AchievementMessagesState, whileCurrent: () -> Bool) async -> Snapshot? {
        guard !isWorking, !hasPendingRename(for: thread.id), whileCurrent(), !Task.isCancelled,
              let title = Self.normalized(draft), title != original else { return nil }
        isWorking = true
        notices[thread.id] = nil
        defer { isWorking = false }
        guard let group = await load(thread, in: inboxID, client: client, messages: messages, whileCurrent: whileCurrent),
              whileCurrent(), !Task.isCancelled else {
            if whileCurrent() && !Task.isCancelled { notices[thread.id] = .unavailable }
            return nil
        }
        guard group.title == original else {
            notices[thread.id] = .changedElsewhere
            return group
        }

        pendingTitles[thread.id] = title
        switch await client.renameMessageGroup(thread.id, title: title) {
        case .declined:
            pendingTitles[thread.id] = nil
            if whileCurrent() && !Task.isCancelled { notices[thread.id] = .declined }
            return nil
        case .uncertain:
            return nil
        case .accepted:
            guard whileCurrent(), !Task.isCancelled else { return nil }
            return await verify(thread, in: inboxID, client: client, messages: messages, whileCurrent: whileCurrent)
        }
    }

    func check(_ thread: AchievementMessageThread, in inboxID: UUID, client: AchievementsClient,
               messages: AchievementMessagesState, whileCurrent: () -> Bool) async -> Snapshot? {
        guard !isWorking, hasPendingRename(for: thread.id), whileCurrent(), !Task.isCancelled else { return nil }
        isWorking = true
        defer { isWorking = false }
        let result = await verify(thread, in: inboxID, client: client, messages: messages, whileCurrent: whileCurrent)
        if result == nil, whileCurrent(), !Task.isCancelled { notices[thread.id] = .checkingUnconfirmed }
        return result
    }

    private func verify(_ thread: AchievementMessageThread, in inboxID: UUID, client: AchievementsClient,
                        messages: AchievementMessagesState, whileCurrent: () -> Bool) async -> Snapshot? {
        guard let title = pendingTitles[thread.id],
              let confirmed = await load(thread, in: inboxID, client: client, messages: messages, whileCurrent: whileCurrent),
              confirmed.title == title, let latest = await client.messageThreads(),
              whileCurrent(), !Task.isCancelled, latest.isComplete, let row = latest.threads.first(where: { $0.id == thread.id }),
              (row.title ?? "") == title, confirmed.conversation.matches(row, viewer: client.server.session.userID) else { return nil }
        messages.updateSummaries(from: latest, for: inboxID, visibility: confirmed.visibility)
        pendingTitles[thread.id] = nil
        notices[thread.id] = .updated
        return confirmed
    }
}

struct AchievementGroupInfoView: View {
    let client: AchievementsClient
    let configuration: AchievementConfiguration
    let profileScope: AchievementProfileScope
    let thread: AchievementMessageThread
    let inboxID: UUID
    let messages: AchievementMessagesState
    let groupInfo: AchievementGroupInfoState
    let didConfirm: (AchievementMessageConversation) -> Void

    private struct Rename {
        let original: String
        let title: String
    }

    @Environment(Accounts.self) private var accounts
    @State private var snapshot: AchievementGroupInfoState.Snapshot?
    @State private var draft = ""
    @State private var loaded = false
    @State private var open = true
    @State private var confirmsRename = false
    @State private var selection: Rename?

    var body: some View {
        Group {
            if allowsGroup, let snapshot {
                Form {
                    Section {
                        TextField("Group Name", text: $draft)
                            .disabled(groupInfo.isWorking || hasPendingRename)
                            .accessibilityIdentifier("achievements.messages.groupInfoTitle")
                        if draft.count > AchievementGroupDraft.titleLimit {
                            Text("Use up to 100 characters.").foregroundStyle(.secondary)
                        }
                        Button("Rename Group") {
                            guard let title = AchievementGroupInfoState.normalized(draft), title != snapshot.title else { return }
                            selection = Rename(original: snapshot.title, title: title)
                            confirmsRename = true
                        }
                        .disabled(!canRename(snapshot))
                        .accessibilityIdentifier("achievements.messages.groupRename")
                        renameStatus
                    }
                    Section("Participants") {
                        ForEach(snapshot.conversation.participantIds, id: \.self) { member in
                            participant(member, snapshot: snapshot)
                        }
                    }
                }
            } else if !allowsGroup {
                ContentUnavailableView("Group Info Unavailable", systemImage: "person.2")
            } else if loaded {
                ContentUnavailableView {
                    Label("Group Info Unavailable", systemImage: "person.2")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading Group Info")
            }
        }
        .navigationTitle("Group Info")
        .onAppear { open = true }
        .onDisappear { open = false }
        .task { await load() }
        .alert("Rename Group?", isPresented: $confirmsRename, presenting: selection) { selected in
            Button("Rename Group") {
                selection = nil
                Task { await rename(selected) }
            }
            Button("Cancel", role: .cancel) { selection = nil }
        } message: { selected in
            if selected.title.isEmpty {
                Text("Clear the name for everyone in this chat?")
            } else {
                Text("Change the group name to \(selected.title) for everyone in this chat?")
            }
        }
    }

    @ViewBuilder
    private var renameStatus: some View {
        if groupInfo.isWorking {
            ProgressView()
        } else if hasPendingRename {
            Text("Group Rename Unconfirmed").font(.headline)
            Text(groupInfo.notice(for: thread.id) == .checkingUnconfirmed
                 ? "The requested name hasn’t been confirmed yet."
                 : "Check Group Name to verify the change.")
                .foregroundStyle(.secondary)
            Button("Check Group Name") { Task { await check() } }
                .accessibilityIdentifier("achievements.messages.groupCheckTitle")
        } else if let notice = groupInfo.notice(for: thread.id) {
            switch notice {
            case .updated: Text("Group Name Updated").foregroundStyle(.secondary)
            case .changedElsewhere: Text("The group name changed. Review it before saving again.")
            case .unavailable: Text("Group Info Unavailable")
            case .declined: Text("Jellyfin declined the rename.")
            case .checkingUnconfirmed: EmptyView()
            }
        }
    }

    private var allowsGroup: Bool {
        configuration.showsFriends && profileScope.allows(in: accounts)
            && messages.inbox?.id == inboxID && messages.inbox?.stillContains(thread) == true
    }

    private var isCurrent: Bool { open && allowsGroup }
    private var hasPendingRename: Bool { groupInfo.hasPendingRename(for: thread.id) }

    private func canRename(_ snapshot: AchievementGroupInfoState.Snapshot) -> Bool {
        guard !groupInfo.isWorking, !hasPendingRename, let normalized = AchievementGroupInfoState.normalized(draft) else { return false }
        return normalized != snapshot.title
    }

    private func participant(_ member: String, snapshot: AchievementGroupInfoState.Snapshot) -> some View {
        let id = AchievementFriendRequest.key(for: member)
        let viewer = AchievementFriendRequest.key(for: profileScope.session.userID)
        let visibleName = snapshot.visibility.name(for: id)
        return HStack {
            if id == viewer {
                Text("You")
            } else if let visibleName {
                Text(visibleName)
            } else if snapshot.visibility.blocked?.contains(id) == true {
                Text("Blocked account")
            } else {
                Text("Unknown participant")
            }
            Spacer()
            if id == viewer || visibleName != nil {
                if snapshot.conversation.createdByUserId.map(AchievementFriendRequest.key(for:)) == id {
                    Text("Owner").foregroundStyle(.secondary)
                } else if snapshot.conversation.adminIds?.contains(where: { AchievementFriendRequest.key(for: $0) == id }) == true {
                    Text("Admin").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func load() async {
        let result = await groupInfo.load(thread, in: inboxID, client: client, messages: messages, whileCurrent: { isCurrent })
        guard isCurrent, !Task.isCancelled else { return }
        loaded = true
        adopt(result)
    }

    private func rename(_ selected: Rename) async {
        let result = await groupInfo.rename(thread, in: inboxID, from: selected.original, to: selected.title,
                                           client: client, messages: messages, whileCurrent: { isCurrent })
        adopt(result)
    }

    private func check() async {
        let result = await groupInfo.check(thread, in: inboxID, client: client, messages: messages, whileCurrent: { isCurrent })
        adopt(result)
    }

    private func adopt(_ result: AchievementGroupInfoState.Snapshot?) {
        guard isCurrent, !Task.isCancelled, let result else { return }
        snapshot = result
        draft = result.title
        if groupInfo.notice(for: thread.id) == .updated { didConfirm(result.conversation) }
    }
}
