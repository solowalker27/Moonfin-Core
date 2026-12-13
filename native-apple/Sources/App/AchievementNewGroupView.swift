import SwiftUI

struct AchievementGroupDraft: Encodable, Equatable, Sendable {
    static let participantLimit = 20
    static let memberLimit = participantLimit - 1
    static let titleLimit = 100

    let title: String?
    let members: [String]

    init?(title: String, members: Set<String>) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = Set(members.map(AchievementFriendRequest.key(for:)))
        guard title.count <= Self.titleLimit, (2...Self.memberLimit).contains(canonical.count),
              canonical.count == members.count, members.allSatisfy(AchievementDirectoryPerson.isValid) else { return nil }
        self.title = trimmed.isEmpty ? nil : trimmed
        self.members = canonical.sorted()
    }

    private enum CodingKeys: String, CodingKey { case title = "Title", members = "ParticipantIds" }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(title, forKey: .title)
        try values.encode(members, forKey: .members)
    }

    func matches(_ thread: AchievementMessageThread) -> Bool {
        thread.kind == .group && thread.knowsParticipants && thread.title == title && Set(thread.participantIDs) == Set(members)
    }

    func matches(_ conversation: AchievementMessageConversation, viewer: String) -> Bool {
        let participants = conversation.participantIds.map(AchievementFriendRequest.key(for:))
        return conversation.type == .group && conversation.title == title
            && AchievementDirectoryPerson.isValid(conversation.id)
            && conversation.createdByUserId.map(AchievementFriendRequest.key(for:)) == viewer
            && participants.count == members.count + 1 && Set(participants) == Set(members + [viewer])
    }
}

enum AchievementGroupCreationReceipt: Sendable {
    case created(AchievementMessageConversation), declined, uncertain
}

@MainActor
@Observable
final class AchievementGroupCreationState {
    enum Issue { case eligibilityChanged, declined, groupNotFound }

    struct Eligibility {
        let friends: [AchievementFriendRequest]
        let names: [String: String]
        let blocked: AchievementBlockedUsers

        func allows(_ draft: AchievementGroupDraft) -> Bool {
            Set(draft.members).isSubset(of: Set(friends.map(\.id)))
        }
    }

    struct Destination {
        let inbox: AchievementMessagesInbox
        let thread: AchievementMessageThread
    }

    private struct Pending {
        let draft: AchievementGroupDraft
        let originalIDs: Set<String>
        var returnedID: String?
    }

    private var pending: Pending?
    private(set) var issue: Issue?
    private(set) var isWorking = false
    var isUnconfirmed: Bool { pending != nil }

    static func eligible(client: AchievementsClient, configuration: AchievementConfiguration) async -> Eligibility? {
        guard configuration.showsFriends, !Task.isCancelled else { return nil }
        async let friends = client.friends(simpleMode: configuration.friendsAreSimple)
        async let blocked = client.blockedUsers()
        async let directory = client.friendDirectory()
        let (relationships, blockList, people) = await (friends, blocked, directory)
        guard let relationships, let blockList, let people, !Task.isCancelled else { return nil }
        let names = AchievementMessagesInbox.names(from: people, excluding: client.server.session.userID)
        let eligible = relationships.groupCandidates.filter { !blockList.contains($0.id) && names[$0.id] != nil }
        return Eligibility(friends: eligible, names: names, blocked: blockList)
    }

    func create(_ draft: AchievementGroupDraft, client: AchievementsClient, configuration: AchievementConfiguration,
                whileCurrent: () -> Bool) async -> Destination? {
        guard !isWorking, pending == nil, configuration.showsFriends, whileCurrent(), !Task.isCancelled else { return nil }
        isWorking = true
        issue = nil
        defer { isWorking = false }

        guard let eligibility = await Self.eligible(client: client, configuration: configuration), whileCurrent(),
              !Task.isCancelled, eligibility.allows(draft),
              let inbox = await client.messageThreads(), whileCurrent(), !Task.isCancelled, inbox.isComplete else {
            if whileCurrent() && !Task.isCancelled { issue = .eligibilityChanged }
            return nil
        }
        let originalIDs = Set(inbox.threads.map(\.id))
        pending = Pending(draft: draft, originalIDs: originalIDs)
        switch await client.createMessageGroup(draft) {
        case .declined:
            pending = nil
            if whileCurrent() && !Task.isCancelled { issue = .declined }
            return nil
        case .uncertain:
            return nil
        case .created(let conversation):
            let viewer = AchievementFriendRequest.key(for: client.server.session.userID)
            guard draft.matches(conversation, viewer: viewer), !originalIDs.contains(conversation.id) else { return nil }
            pending?.returnedID = conversation.id
            guard whileCurrent(), !Task.isCancelled else { return nil }
            return await verifyPending(client: client, configuration: configuration, whileCurrent: whileCurrent)
        }
    }

    func check(client: AchievementsClient, configuration: AchievementConfiguration,
               whileCurrent: () -> Bool) async -> Destination? {
        guard !isWorking, pending != nil, configuration.showsFriends, whileCurrent(), !Task.isCancelled else { return nil }
        isWorking = true
        issue = nil
        defer { isWorking = false }
        let result = await verifyPending(client: client, configuration: configuration, whileCurrent: whileCurrent)
        if result == nil, whileCurrent(), !Task.isCancelled { issue = .groupNotFound }
        return result
    }

    private func verifyPending(client: AchievementsClient, configuration: AchievementConfiguration,
                               whileCurrent: () -> Bool) async -> Destination? {
        guard let pending, let eligibility = await Self.eligible(client: client, configuration: configuration),
              whileCurrent(), !Task.isCancelled, eligibility.allows(pending.draft),
              let latest = await client.messageThreads(), whileCurrent(), !Task.isCancelled, latest.isComplete else { return nil }
        let candidates = latest.threads.filter { thread in
            !pending.originalIDs.contains(thread.id) && pending.draft.matches(thread)
                && (pending.returnedID == nil || pending.returnedID == thread.id)
        }
        let viewer = AchievementFriendRequest.key(for: client.server.session.userID)
        guard candidates.count == 1, let thread = candidates.first,
              let verified = await client.messageConversation(thread.id), whileCurrent(), !Task.isCancelled,
              verified.id == thread.id, pending.draft.matches(verified, viewer: viewer) else { return nil }
        self.pending = nil
        let inbox = AchievementMessagesInbox(threads: latest.threads, names: eligibility.names, blocked: eligibility.blocked)
        return Destination(inbox: inbox, thread: thread)
    }
}

struct AchievementNewGroupView: View {
    let client: AchievementsClient
    let configuration: AchievementConfiguration
    let profileScope: AchievementProfileScope
    let creation: AchievementGroupCreationState
    let messages: AchievementMessagesState
    let delivery: AchievementMessageDeliveryState
    let groupInfo: AchievementGroupInfoState

    @Environment(Accounts.self) private var accounts
    @State private var eligibility: AchievementGroupCreationState.Eligibility?
    @State private var loaded = false
    @State private var title = ""
    @State private var members = Set<String>()
    @State private var confirming = false
    @State private var selection: AchievementGroupDraft?
    @State private var destination: AchievementGroupCreationState.Destination?
    @State private var opensGroup = false
    @State private var open = true

    var body: some View {
        Group {
            if isCurrent {
                Form {
                    Section {
                        TextField("Group Name (Optional)", text: $title)
                            .accessibilityIdentifier("achievements.messages.groupTitle")
                        if title.count > AchievementGroupDraft.titleLimit {
                            Text("Use up to 100 characters.").foregroundStyle(.secondary)
                        }
                    }
                    .disabled(creation.isWorking || creation.isUnconfirmed)

                    Section("Friends") {
                        if let eligibility {
                            if eligibility.friends.isEmpty {
                                Text("No eligible friends to add.").foregroundStyle(.secondary)
                            }
                            ForEach(eligibility.friends) { friend in
                                Button {
                                    if members.contains(friend.id) { members.remove(friend.id) } else { members.insert(friend.id) }
                                } label: {
                                    Label(friend.name, systemImage: members.contains(friend.id) ? "checkmark.circle.fill" : "circle")
                                }
                                .accessibilityIdentifier("achievements.messages.groupFriend.\(friend.id)")
                                .disabled(!members.contains(friend.id) && members.count >= AchievementGroupDraft.memberLimit)
                            }
                        } else if loaded {
                            Button("Refresh Friends") { Task { await load() } }
                        } else {
                            ProgressView("Loading Friends")
                        }
                    }
                    .disabled(creation.isWorking || creation.isUnconfirmed)

                    Section {
                        Button("Create Group") {
                            selection = draft
                            confirming = selection != nil
                        }
                        .accessibilityIdentifier("achievements.messages.groupCreate")
                        .disabled(draft == nil || creation.isWorking || creation.isUnconfirmed || eligibility == nil)
                        if creation.isWorking {
                            ProgressView()
                        } else if creation.isUnconfirmed {
                            Text("Group Creation Unconfirmed").font(.headline)
                            Text(creation.issue == .groupNotFound
                                 ? "Moonfin hasn’t found a matching group yet."
                                 : "Check Messages to see whether Jellyfin created the group.")
                                .foregroundStyle(.secondary)
                            Button("Check Messages") { Task { await check() } }
                                .accessibilityIdentifier("achievements.messages.groupCheck")
                        } else if let issue = creation.issue {
                            if issue == .eligibilityChanged {
                                Text("Friend availability changed. Choose from the refreshed list.")
                            } else {
                                Text("Jellyfin declined the group.")
                            }
                        }
                    } footer: {
                        Text("Choose 2 to 19 friends.")
                    }
                }
            } else {
                ContentUnavailableView("Messages Unavailable", systemImage: "bubble.left.and.bubble.right")
            }
        }
        .navigationTitle("New Group")
        .onAppear { open = true }
        .onDisappear { open = false }
        .task { await load() }
        .alert("Create Group?", isPresented: $confirming, presenting: selection) { draft in
            Button("Create Group") {
                selection = nil
                Task { await create(draft) }
            }
            Button("Cancel", role: .cancel) { selection = nil }
        } message: { draft in
            Text("\(draft.members.count) friends will be added to the chat.")
        }
        .navigationDestination(isPresented: $opensGroup) {
            if let destination {
                AchievementMessageDetailsView(client: client, profileScope: profileScope, configuration: configuration,
                                              messages: messages, inbox: destination.inbox, thread: destination.thread, delivery: delivery, groupInfo: groupInfo)
            }
        }
    }

    private var isCurrent: Bool { open && configuration.showsFriends && profileScope.allows(in: accounts) }
    private var draft: AchievementGroupDraft? { AchievementGroupDraft(title: title, members: members) }

    private func load() async {
        let latest = await AchievementGroupCreationState.eligible(client: client, configuration: configuration)
        guard isCurrent, !Task.isCancelled else { return }
        eligibility = latest
        loaded = true
        members.formIntersection(Set(latest?.friends.map(\.id) ?? []))
    }

    private func create(_ draft: AchievementGroupDraft) async {
        if let created = await creation.create(draft, client: client, configuration: configuration, whileCurrent: { isCurrent }) {
            show(created)
        } else if creation.issue == .eligibilityChanged {
            await load()
        }
    }

    private func check() async {
        if let verified = await creation.check(client: client, configuration: configuration, whileCurrent: { isCurrent }) {
            show(verified)
        }
    }

    private func show(_ verified: AchievementGroupCreationState.Destination) {
        guard isCurrent, !Task.isCancelled else { return }
        messages.installGroupInbox(verified.inbox)
        destination = verified
        title = ""
        members = []
        opensGroup = true
    }
}
