import SwiftUI

enum AchievementGroupMutationReceipt: Sendable {
    case accepted, declined, uncertain
}

@MainActor
@Observable
final class AchievementGroupInfoState {
    enum Notice { case updated, changedElsewhere, unavailable, declined, checkingUnconfirmed }
    enum AdditionNotice { case added, unavailable, declined, checkingUnconfirmed }
    enum RemovalNotice { case removed, unavailable, declined, checkingUnconfirmed }
    enum LeaveNotice { case unavailable, declined, checkingUnconfirmed }

    struct Snapshot {
        let conversation: AchievementMessageConversation
        let visibility: AchievementMessagesInbox
        var title: String { conversation.title ?? "" }
    }

    struct MembershipUpdate {
        let thread: AchievementMessageThread
        let snapshot: Snapshot
        let latest: AchievementMessageThreadList
    }

    enum RosterReadback {
        case roster(MembershipUpdate), closed(AchievementMessageThreadList)
    }

    private struct PendingMemberChange {
        enum Kind { case addition, removal, leave }

        let kind: Kind
        let original: Set<String>
        let target: String
        var expected: Set<String> {
            switch kind {
            case .addition: original.union([target])
            case .removal: original.subtracting([target])
            case .leave: original
            }
        }
    }

    private var pendingTitles: [String: String] = [:]
    private var pendingMembers: [String: PendingMemberChange] = [:]
    private var notices: [String: Notice] = [:]
    private var additions: [String: AdditionNotice] = [:]
    private var removals: [String: RemovalNotice] = [:]
    private var leaves: [String: LeaveNotice] = [:]
    private(set) var isWorking = false

    func hasPendingRename(for id: String) -> Bool { pendingTitles[id] != nil }
    func notice(for id: String) -> Notice? { notices[id] }
    func hasPendingAddition(for id: String) -> Bool { pendingMembers[id]?.kind == .addition }
    func hasPendingRemoval(for id: String) -> Bool { pendingMembers[id]?.kind == .removal }
    func hasPendingLeave(for id: String) -> Bool { pendingMembers[id]?.kind == .leave }
    func additionNotice(for id: String) -> AdditionNotice? { additions[id] }
    func removalNotice(for id: String) -> RemovalNotice? { removals[id] }
    func leaveNotice(for id: String) -> LeaveNotice? { leaves[id] }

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
        return await snapshot(for: group, thread: thread, in: inboxID, client: client, whileCurrent: {
            whileCurrent() && messages.inbox?.id == inboxID && messages.inbox?.stillContains(thread) == true
        })
    }

    func rename(_ thread: AchievementMessageThread, in inboxID: UUID, from original: String, to draft: String,
                client: AchievementsClient, messages: AchievementMessagesState, whileCurrent: () -> Bool) async -> Snapshot? {
        guard !isWorking, !hasPendingRename(for: thread.id), pendingMembers[thread.id] == nil, whileCurrent(), !Task.isCancelled,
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

    func candidates(for thread: AchievementMessageThread, in inboxID: UUID, client: AchievementsClient,
                    configuration: AchievementConfiguration, messages: AchievementMessagesState,
                    whileCurrent: () -> Bool) async -> [AchievementFriendRequest]? {
        guard let group = await load(thread, in: inboxID, client: client, messages: messages, whileCurrent: whileCurrent),
              group.conversation.participantIds.count < AchievementGroupDraft.participantLimit,
              let eligible = await AchievementGroupCreationState.eligible(client: client, configuration: configuration),
              whileCurrent(), !Task.isCancelled else { return nil }
        let present = Set(group.conversation.participantIds.map(AchievementFriendRequest.key(for:)))
        return eligible.friends.filter { !present.contains($0.id) }
    }

    func addMember(_ person: AchievementFriendRequest, to thread: AchievementMessageThread, in inboxID: UUID,
                   client: AchievementsClient, configuration: AchievementConfiguration, messages: AchievementMessagesState,
                   whileCurrent: () -> Bool) async -> MembershipUpdate? {
        guard !isWorking, !hasPendingRename(for: thread.id), pendingMembers[thread.id] == nil, whileCurrent(),
              !Task.isCancelled, AchievementDirectoryPerson.isValid(person.userID) else { return nil }
        isWorking = true
        additions[thread.id] = nil
        removals[thread.id] = nil
        defer { isWorking = false }

        guard let candidates = await candidates(for: thread, in: inboxID, client: client, configuration: configuration,
                                                 messages: messages, whileCurrent: whileCurrent),
              candidates.contains(person), whileCurrent(), !Task.isCancelled else {
            if whileCurrent() && !Task.isCancelled { additions[thread.id] = .unavailable }
            return nil
        }
        pendingMembers[thread.id] = PendingMemberChange(kind: .addition, original: Set(thread.participantIDs), target: person.id)
        switch await client.addMessageGroupMember(thread.id, person: person.userID) {
        case .declined:
            pendingMembers[thread.id] = nil
            if whileCurrent() && !Task.isCancelled { additions[thread.id] = .declined }
            return nil
        case .uncertain:
            return nil
        case .accepted:
            guard whileCurrent(), !Task.isCancelled else { return nil }
            guard case .roster(let update)? = await verifyMemberChange(in: thread, inboxID: inboxID, client: client, messages: messages,
                                                                       whileCurrent: whileCurrent) else { return nil }
            return update
        }
    }

    func checkMember(in thread: AchievementMessageThread, inboxID: UUID, client: AchievementsClient,
                     messages: AchievementMessagesState, whileCurrent: () -> Bool) async -> MembershipUpdate? {
        guard !isWorking, hasPendingAddition(for: thread.id), whileCurrent(), !Task.isCancelled else { return nil }
        isWorking = true
        defer { isWorking = false }
        guard case .roster(let update)? = await verifyMemberChange(in: thread, inboxID: inboxID, client: client, messages: messages,
                                                                   whileCurrent: whileCurrent) else {
            if whileCurrent(), !Task.isCancelled { additions[thread.id] = .checkingUnconfirmed }
            return nil
        }
        return update
    }

    func removeMember(_ person: String, from thread: AchievementMessageThread, in inboxID: UUID, expectsDissolution: Bool,
                      client: AchievementsClient, messages: AchievementMessagesState,
                      whileCurrent: () -> Bool) async -> RosterReadback? {
        guard !isWorking, !hasPendingRename(for: thread.id), pendingMembers[thread.id] == nil, whileCurrent(),
              !Task.isCancelled, AchievementDirectoryPerson.isValid(person) else { return nil }
        isWorking = true
        removals[thread.id] = nil
        additions[thread.id] = nil
        defer { isWorking = false }

        let target = AchievementFriendRequest.key(for: person)
        let pending = PendingMemberChange(kind: .removal, original: Set(thread.participantIDs), target: target)
        guard let group = await load(thread, in: inboxID, client: client, messages: messages, whileCurrent: whileCurrent),
              whileCurrent(), !Task.isCancelled, pending.original.contains(target), expectsDissolution == pending.expected.isEmpty,
              group.conversation.canRemoveMember(target, by: client.server.session.userID) else {
            if whileCurrent(), !Task.isCancelled { removals[thread.id] = .unavailable }
            return nil
        }
        pendingMembers[thread.id] = pending
        switch await client.removeMessageGroupMember(thread.id, person: person) {
        case .declined:
            pendingMembers[thread.id] = nil
            if whileCurrent(), !Task.isCancelled { removals[thread.id] = .declined }
            return nil
        case .uncertain:
            return nil
        case .accepted:
            guard whileCurrent(), !Task.isCancelled else { return nil }
            return await verifyMemberChange(in: thread, inboxID: inboxID, client: client, messages: messages, whileCurrent: whileCurrent)
        }
    }

    func checkRemoval(in thread: AchievementMessageThread, inboxID: UUID, client: AchievementsClient,
                      messages: AchievementMessagesState, whileCurrent: () -> Bool) async -> RosterReadback? {
        guard !isWorking, hasPendingRemoval(for: thread.id), whileCurrent(), !Task.isCancelled else { return nil }
        isWorking = true
        defer { isWorking = false }
        let result = await verifyMemberChange(in: thread, inboxID: inboxID, client: client, messages: messages,
                                              whileCurrent: whileCurrent)
        if result == nil, whileCurrent(), !Task.isCancelled { removals[thread.id] = .checkingUnconfirmed }
        return result
    }

    func leaveGroup(_ thread: AchievementMessageThread, in inboxID: UUID, confirmed consequence: AchievementGroupLeaveConsequence,
                    client: AchievementsClient, messages: AchievementMessagesState,
                    whileCurrent: () -> Bool) async -> AchievementMessageThreadList? {
        guard !isWorking, !hasPendingRename(for: thread.id), pendingMembers[thread.id] == nil, whileCurrent(),
              !Task.isCancelled else { return nil }
        isWorking = true
        leaves[thread.id] = nil
        defer { isWorking = false }

        let viewer = client.server.session.userID
        guard let group = await load(thread, in: inboxID, client: client, messages: messages, whileCurrent: whileCurrent),
              whileCurrent(), !Task.isCancelled, group.conversation.leaveConsequence(for: viewer) == consequence else {
            if whileCurrent(), !Task.isCancelled { leaves[thread.id] = .unavailable }
            return nil
        }
        pendingMembers[thread.id] = PendingMemberChange(kind: .leave, original: Set(thread.participantIDs),
                                                         target: AchievementFriendRequest.key(for: viewer))
        switch await client.leaveMessageGroup(thread.id) {
        case .declined:
            pendingMembers[thread.id] = nil
            if whileCurrent(), !Task.isCancelled { leaves[thread.id] = .declined }
            return nil
        case .uncertain:
            return nil
        case .accepted:
            guard whileCurrent(), !Task.isCancelled,
                  case .closed(let latest)? = await verifyMemberChange(in: thread, inboxID: inboxID, client: client,
                                                                        messages: messages, whileCurrent: whileCurrent) else { return nil }
            return latest
        }
    }

    func checkLeave(in thread: AchievementMessageThread, inboxID: UUID, client: AchievementsClient,
                    messages: AchievementMessagesState, whileCurrent: () -> Bool) async -> AchievementMessageThreadList? {
        guard !isWorking, hasPendingLeave(for: thread.id), whileCurrent(), !Task.isCancelled else { return nil }
        isWorking = true
        defer { isWorking = false }
        if case .closed(let latest)? = await verifyMemberChange(in: thread, inboxID: inboxID, client: client,
                                                                messages: messages, whileCurrent: whileCurrent) {
            return latest
        }
        if whileCurrent(), !Task.isCancelled { leaves[thread.id] = .checkingUnconfirmed }
        return nil
    }

    private func verifyMemberChange(in thread: AchievementMessageThread, inboxID: UUID, client: AchievementsClient,
                                    messages: AchievementMessagesState, whileCurrent: () -> Bool) async -> RosterReadback? {
        let visible = Set(thread.participantIDs)
        let viewer = client.server.session.userID
        func current() -> Bool {
            whileCurrent() && messages.inbox?.id == inboxID && messages.inbox?.stillContains(thread) == true
        }
        guard let pending = pendingMembers[thread.id], visible == pending.original || visible == pending.expected,
              let latest = await client.messageThreads(), current(), !Task.isCancelled, latest.isComplete else { return nil }
        let listed = latest.threads.first { $0.id == thread.id }
        if pending.kind != .addition, listed == nil {
            guard case .notAccessible = await client.messageConversationStatus(thread.id),
                  current(), !Task.isCancelled else { return nil }
            pendingMembers[thread.id] = nil
            if pending.kind == .removal { removals[thread.id] = .removed }
            return .closed(latest)
        }

        guard pending.kind != .leave, let row = listed, row.kind == .group, row.knowsParticipants,
              Set(row.participantIDs) == pending.expected, let group = await client.messageConversation(thread.id),
              current(), !Task.isCancelled, group.matches(row, viewer: viewer), group.participantIds.count == row.participantIDs.count + 1,
              let updated = await snapshot(for: group, thread: row, in: inboxID, client: client, whileCurrent: current) else { return nil }
        pendingMembers[thread.id] = nil
        if pending.kind == .addition {
            additions[thread.id] = .added
        } else {
            removals[thread.id] = .removed
        }
        return .roster(MembershipUpdate(thread: row, snapshot: updated, latest: latest))
    }

    private func snapshot(for group: AchievementMessageConversation, thread: AchievementMessageThread, in inboxID: UUID,
                          client: AchievementsClient, whileCurrent: () -> Bool) async -> Snapshot? {
        async let directory = client.friendDirectory()
        async let blocked = client.blockedUsers()
        let (people, blockList) = await (directory, blocked)
        guard whileCurrent(), !Task.isCancelled else { return nil }
        let names = AchievementMessagesInbox.names(from: people, excluding: client.server.session.userID)
        return Snapshot(conversation: group,
                        visibility: AchievementMessagesInbox(id: inboxID, threads: [thread], names: names, blocked: blockList))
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
    let didConfirm: (AchievementMessageConversation, AchievementMessageThread?) -> Void
    let closeGroup: () -> Void

    private struct Removal {
        let participant: String
        let displayName: String?
        let expectsDissolution: Bool
    }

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
    @State private var confirmsRemoval = false
    @State private var removal: Removal?
    @State private var confirmsLeave = false
    @State private var leaveConsequence: AchievementGroupLeaveConsequence?
    @State private var adoptedThread: AchievementMessageThread?
    @State private var candidates: [AchievementFriendRequest] = []
    @State private var loadsPicker = false
    @State private var pickerUnavailable = false
    @State private var presentsPicker = false
    @State private var confirmedCandidate: AchievementFriendRequest?

    private var selectedThread: AchievementMessageThread { adoptedThread ?? thread }

    var body: some View {
        Group {
            if allowsGroup, let snapshot {
                Form {
                    Section {
                        TextField("Group Name", text: $draft)
                            .disabled(!canEditRoster)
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
                    Section {
                        Button("Add People", systemImage: "person.badge.plus") {
                            Task { await pickPerson() }
                        }
                        .disabled(!canAdd(to: snapshot))
                        .accessibilityIdentifier("achievements.messages.addPeople")
                        additionStatus
                    }
                    Section("Participants") {
                        ForEach(snapshot.conversation.participantIds, id: \.self) { member in
                            participant(member, snapshot: snapshot)
                        }
                        removalStatus
                    }
                    Section {
                        Button("Leave Group", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            leaveConsequence = snapshot.conversation.leaveConsequence(for: profileScope.session.userID)
                            confirmsLeave = leaveConsequence != nil
                        }
                        .disabled(!canEditRoster || snapshot.conversation.leaveConsequence(for: profileScope.session.userID) == nil)
                        .accessibilityIdentifier("achievements.messages.leaveGroup")
                        leaveStatus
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
        .sheet(isPresented: $presentsPicker, onDismiss: submitConfirmedCandidate) {
            NavigationStack {
                GroupMemberPicker(candidates: candidates) { person in
                    confirmedCandidate = person
                    presentsPicker = false
                }
            }
        }
        .alert("Remove from Group?", isPresented: $confirmsRemoval, presenting: removal) { chosen in
            Button("Remove", role: .destructive) { Task { await remove(chosen) } }
            Button("Cancel", role: .cancel) { removal = nil }
        } message: { chosen in
            if let name = chosen.displayName {
                if chosen.expectsDissolution {
                    Text("Removing \(name) leaves only one participant. Jellyfin will delete the group and its message history.")
                } else {
                    Text("Remove \(name)? Jellyfin deletes the group and its message history if fewer than two participants remain.")
                }
            } else if chosen.expectsDissolution {
                Text("Removing this participant leaves only one. Jellyfin will delete the group and its message history.")
            } else {
                Text("Remove this participant? Jellyfin deletes the group and its message history if fewer than two participants remain.")
            }
        }
        .alert("Leave Group?", isPresented: $confirmsLeave, presenting: leaveConsequence) { consequence in
            Button("Leave Group", role: .destructive) { Task { await leave(consequence) } }
            Button("Cancel", role: .cancel) { leaveConsequence = nil }
        } message: { consequence in
            switch consequence {
            case .dissolves:
                Text("After you leave, fewer than two participants will remain. Jellyfin will delete the group and its message history.")
            case .ownerRemainsRecorded:
                Text("You will stay recorded as the owner of a surviving group. Someone will have to add you back to rejoin. Jellyfin deletes the group and its message history if fewer than two participants remain.")
            case .losesAdminRole:
                Text("You will give up your admin role. Someone will have to add you back to rejoin. Jellyfin deletes the group and its message history if fewer than two participants remain.")
            case .ordinary:
                Text("Someone will have to add you back to rejoin. Jellyfin deletes the group and its message history if fewer than two participants remain.")
            }
        }
        .alert("Couldn’t Load Friends", isPresented: $pickerUnavailable) {
            Button("OK", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var additionStatus: some View {
        if loadsPicker {
            ProgressView("Loading Friends")
        } else if hasPendingAddition {
            Text("Group Addition Unconfirmed").font(.headline)
            Text(groupInfo.additionNotice(for: selectedThread.id) == .checkingUnconfirmed
                 ? "The updated participants haven’t been confirmed yet."
                 : "Check Participants to verify the addition.")
                .foregroundStyle(.secondary)
            Button("Check Participants") { Task { await checkAddition() } }
                .disabled(groupInfo.isWorking)
                .accessibilityIdentifier("achievements.messages.checkParticipants")
        } else if let notice = groupInfo.additionNotice(for: selectedThread.id) {
            switch notice {
            case .added: Text("Group Member Added").foregroundStyle(.secondary)
            case .unavailable: Text("The friend or group is no longer available.")
            case .declined: Text("Jellyfin declined the addition.")
            case .checkingUnconfirmed: EmptyView()
            }
        }
    }

    @ViewBuilder
    private var removalStatus: some View {
        if hasPendingRemoval {
            Text("Group Removal Unconfirmed").font(.headline)
            Text(groupInfo.removalNotice(for: selectedThread.id) == .checkingUnconfirmed
                 ? "Jellyfin hasn’t confirmed the updated participants or group closure."
                 : "Check Participants to verify the change.")
                .foregroundStyle(.secondary)
            Button("Check Participants") { Task { await checkRemoval() } }
                .disabled(groupInfo.isWorking)
                .accessibilityIdentifier("achievements.messages.checkParticipantsAfterRemoval")
        } else if let notice = groupInfo.removalNotice(for: selectedThread.id) {
            switch notice {
            case .removed: Text("Group Member Removed").foregroundStyle(.secondary)
            case .unavailable: Text("The group or your permission to remove this participant changed.")
            case .declined: Text("Jellyfin declined the removal.")
            case .checkingUnconfirmed: EmptyView()
            }
        }
    }

    @ViewBuilder
    private var leaveStatus: some View {
        if hasPendingLeave {
            Text("Group Leave Unconfirmed").font(.headline)
            Text(groupInfo.leaveNotice(for: selectedThread.id) == .checkingUnconfirmed
                 ? "Jellyfin hasn’t confirmed that you left the group."
                 : "Check Group Status to verify that you left.")
                .foregroundStyle(.secondary)
            Button("Check Group Status") { Task { await checkLeave() } }
                .disabled(groupInfo.isWorking)
                .accessibilityIdentifier("achievements.messages.checkGroupLeave")
        } else if let notice = groupInfo.leaveNotice(for: selectedThread.id) {
            switch notice {
            case .unavailable: Text("The group or your role changed. Reopen Group Info before leaving.")
            case .declined: Text("Jellyfin declined the request to leave.")
            case .checkingUnconfirmed: EmptyView()
            }
        }
    }

    @ViewBuilder
    private var renameStatus: some View {
        if groupInfo.isWorking {
            ProgressView()
        } else if hasPendingRename {
            Text("Group Rename Unconfirmed").font(.headline)
            Text(groupInfo.notice(for: selectedThread.id) == .checkingUnconfirmed
                 ? "The requested name hasn’t been confirmed yet."
                 : "Check Group Name to verify the change.")
                .foregroundStyle(.secondary)
            Button("Check Group Name") { Task { await check() } }
                .accessibilityIdentifier("achievements.messages.groupCheckTitle")
        } else if let notice = groupInfo.notice(for: selectedThread.id) {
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
            && messages.inbox?.id == inboxID && messages.inbox?.stillContains(selectedThread) == true
    }

    private var isCurrent: Bool { open && allowsGroup }
    private var hasPendingRename: Bool { groupInfo.hasPendingRename(for: selectedThread.id) }
    private var hasPendingAddition: Bool { groupInfo.hasPendingAddition(for: selectedThread.id) }
    private var hasPendingRemoval: Bool { groupInfo.hasPendingRemoval(for: selectedThread.id) }
    private var hasPendingLeave: Bool { groupInfo.hasPendingLeave(for: selectedThread.id) }

    private var canEditRoster: Bool {
        !groupInfo.isWorking && !hasPendingRename && !hasPendingAddition && !hasPendingRemoval && !hasPendingLeave
    }

    private func canAdd(to snapshot: AchievementGroupInfoState.Snapshot) -> Bool {
        canEditRoster && !loadsPicker && snapshot.conversation.participantIds.count < AchievementGroupDraft.participantLimit
    }

    private func canRename(_ snapshot: AchievementGroupInfoState.Snapshot) -> Bool {
        guard canEditRoster, let normalized = AchievementGroupInfoState.normalized(draft) else { return false }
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
            if snapshot.conversation.canRemoveMember(id, by: viewer), AchievementDirectoryPerson.isValid(member) {
                Button("Remove from Group", systemImage: "person.badge.minus", role: .destructive) {
                    removal = Removal(participant: member, displayName: visibleName,
                                      expectsDissolution: snapshot.conversation.participantIds.count == 2)
                    confirmsRemoval = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(!canEditRoster)
                .accessibilityIdentifier("achievements.messages.groupRemove.\(id)")
            }
        }
    }

    private func load() async {
        let result = await groupInfo.load(selectedThread, in: inboxID, client: client, messages: messages, whileCurrent: { isCurrent })
        guard isCurrent, !Task.isCancelled else { return }
        loaded = true
        adopt(result)
    }

    private func rename(_ selected: Rename) async {
        let result = await groupInfo.rename(selectedThread, in: inboxID, from: selected.original, to: selected.title,
                                           client: client, messages: messages, whileCurrent: { isCurrent })
        adopt(result)
    }

    private func check() async {
        let result = await groupInfo.check(selectedThread, in: inboxID, client: client, messages: messages, whileCurrent: { isCurrent })
        adopt(result)
    }

    private func pickPerson() async {
        guard let snapshot, canAdd(to: snapshot), isCurrent else { return }
        loadsPicker = true
        defer { loadsPicker = false }
        let available = await groupInfo.candidates(for: selectedThread, in: inboxID, client: client, configuration: configuration,
                                                   messages: messages, whileCurrent: { isCurrent })
        guard isCurrent, !Task.isCancelled else { return }
        guard let available else {
            pickerUnavailable = true
            return
        }
        candidates = available
        confirmedCandidate = nil
        presentsPicker = true
    }

    private func submitConfirmedCandidate() {
        guard let person = confirmedCandidate else { return }
        confirmedCandidate = nil
        Task { await add(person) }
    }

    private func add(_ person: AchievementFriendRequest) async {
        let result = await groupInfo.addMember(person, to: selectedThread, in: inboxID, client: client,
                                               configuration: configuration, messages: messages, whileCurrent: { isCurrent })
        adopt(result)
    }

    private func checkAddition() async {
        let result = await groupInfo.checkMember(in: selectedThread, inboxID: inboxID, client: client,
                                                messages: messages, whileCurrent: { isCurrent })
        adopt(result)
    }

    private func remove(_ chosen: Removal) async {
        let result = await groupInfo.removeMember(chosen.participant, from: selectedThread, in: inboxID,
                                                  expectsDissolution: chosen.expectsDissolution, client: client,
                                                  messages: messages, whileCurrent: { isCurrent })
        adoptRemoval(result)
    }

    private func checkRemoval() async {
        let result = await groupInfo.checkRemoval(in: selectedThread, inboxID: inboxID, client: client,
                                                 messages: messages, whileCurrent: { isCurrent })
        adoptRemoval(result)
    }

    private func adoptRemoval(_ result: AchievementGroupInfoState.RosterReadback?) {
        guard isCurrent, !Task.isCancelled, let result else { return }
        switch result {
        case .roster(let update):
            adopt(update)
        case .closed(let latest):
            adoptClosedGroup(latest)
        }
    }

    private func leave(_ consequence: AchievementGroupLeaveConsequence) async {
        let latest = await groupInfo.leaveGroup(selectedThread, in: inboxID, confirmed: consequence, client: client,
                                               messages: messages, whileCurrent: { isCurrent })
        adoptClosedGroup(latest)
    }

    private func checkLeave() async {
        let latest = await groupInfo.checkLeave(in: selectedThread, inboxID: inboxID, client: client,
                                               messages: messages, whileCurrent: { isCurrent })
        adoptClosedGroup(latest)
    }

    private func adoptClosedGroup(_ latest: AchievementMessageThreadList?) {
        guard isCurrent, !Task.isCancelled, let latest, let current = messages.inbox else { return }
        closeGroup()
        messages.updateSummaries(from: latest, for: inboxID, visibility: current)
    }

    private func adopt(_ update: AchievementGroupInfoState.MembershipUpdate?) {
        guard isCurrent, !Task.isCancelled, let update else { return }
        adoptedThread = update.thread
        snapshot = update.snapshot
        draft = update.snapshot.title
        didConfirm(update.snapshot.conversation, update.thread)
        messages.updateSummaries(from: update.latest, for: inboxID, visibility: update.snapshot.visibility)
    }

    private func adopt(_ result: AchievementGroupInfoState.Snapshot?) {
        guard isCurrent, !Task.isCancelled, let result else { return }
        snapshot = result
        draft = result.title
        if groupInfo.notice(for: selectedThread.id) == .updated { didConfirm(result.conversation, nil) }
    }
}


private struct GroupMemberPicker: View {
    let candidates: [AchievementFriendRequest]
    let confirm: (AchievementFriendRequest) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var candidate: AchievementFriendRequest?
    @State private var confirmsAddition = false

    var body: some View {
        Group {
            if candidates.isEmpty {
                ContentUnavailableView("No one left to add.", systemImage: "person.2")
            } else {
                List(candidates) { person in
                    Button(person.name) {
                        candidate = person
                        confirmsAddition = true
                    }
                        .accessibilityIdentifier("achievements.messages.groupCandidate.\(person.id)")
                }
            }
        }
        .navigationTitle("Add People")
        .alert("Add to Group?", isPresented: $confirmsAddition, presenting: candidate) { person in
            Button("Add Person") { confirm(person) }
            Button("Cancel", role: .cancel) { candidate = nil }
        } message: { person in
            Text("Add \(person.name) to this group chat?")
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) { dismiss() }
            }
        }
    }
}
