import SwiftUI

@MainActor
@Observable
final class AchievementFriendsState {
    let privacy = AchievementFriendPrivacyState()
    let messageDelivery = AchievementMessageDeliveryState()
    let directChat = AchievementDirectChatState()
    let groupCreation = AchievementGroupCreationState()
    let groupInfo = AchievementGroupInfoState()
    private(set) var list: AchievementFriendsList?
    private(set) var blocked: AchievementBlockedUsers?
    private(set) var needsBlockRefresh = false
    private var blockLoadID: UUID?
    private var unconfirmedDirectBlocks: Set<String> = []
    private enum Mutation { case accepting, sending, removing, changingBlock, savingPrivacy }
    private var mutation: Mutation?
    var isAccepting: Bool { mutation == .accepting }
    var isSending: Bool { mutation == .sending }
    var isRemoving: Bool { mutation == .removing }
    var isChangingBlock: Bool { mutation == .changingBlock }
    var isUpdating: Bool { mutation != nil }
    private(set) var needsRefresh = false
    private var loadID: UUID?

    func load(client: AchievementsClient, configuration: AchievementConfiguration, whileCurrent: () -> Bool) async {
        guard configuration.showsFriends, whileCurrent(), !Task.isCancelled, !isUpdating else { return }
        let id = UUID()
        loadID = id
        guard let updated = await client.friends(simpleMode: configuration.friendsAreSimple),
              loadID == id, whileCurrent(), !Task.isCancelled else { return }
        list = updated
        needsRefresh = false
    }

    func canAccept(_ person: AchievementFriendRequest, configuration: AchievementConfiguration) -> Bool {
        configuration.showsFriends && !configuration.friendsAreSimple && !isUpdating && !needsRefresh
            && list?.simpleMode == false && list?.incoming.contains(person) == true
    }

    func accept(_ person: AchievementFriendRequest, client: AchievementsClient, configuration: AchievementConfiguration,
                whileCurrent: () -> Bool) async {
        guard whileCurrent(), !Task.isCancelled, canAccept(person, configuration: configuration) else { return }
        loadID = nil
        mutation = .accepting
        defer { mutation = nil }
        // A cancelled or incomplete exchange can still have reached the server.
        // Require a fresh list before permitting another acceptance.
        needsRefresh = true
        guard await client.acceptFriend(person.userID), whileCurrent(), !Task.isCancelled,
              let updated = await client.friends(), whileCurrent(), !Task.isCancelled,
              updated.friends.contains(where: { $0.id == person.id }),
              !updated.incoming.contains(where: { $0.id == person.id }) else { return }
        list = updated
        needsRefresh = false
    }

    func loadBlocked(client: AchievementsClient, configuration: AchievementConfiguration, whileCurrent: () -> Bool) async {
        guard configuration.showsFriends, whileCurrent(), !Task.isCancelled, !isChangingBlock else { return }
        let id = UUID()
        blockLoadID = id
        let latest = await client.blockedUsers()
        guard blockLoadID == id, whileCurrent(), !Task.isCancelled else { return }
        if let latest { adoptBlockedUsers(latest) }
        needsBlockRefresh = latest == nil && blocked != nil
    }

    func canUpdateBlock(_ change: AchievementBlockChange, configuration: AchievementConfiguration) -> Bool {
        guard configuration.showsFriends, !isUpdating, !privacy.needsRefresh, !needsBlockRefresh, let blocked,
              AchievementDirectoryPerson.isValid(change.id), blocked.contains(change.id) != change.blocks else { return false }
        switch change {
        case .block(let person):
            return !unconfirmedDirectBlocks.contains(person.id) && list?.friends.contains { $0.person == person } == true
        case .direct: return false
        case .unblock: return true
        }
    }

    func updateBlock(_ change: AchievementBlockChange, client: AchievementsClient, configuration: AchievementConfiguration,
                     whileCurrent: () -> Bool) async -> Bool {
        guard whileCurrent(), !Task.isCancelled, canUpdateBlock(change, configuration: configuration) else { return false }
        mutation = .changingBlock
        blockLoadID = nil
        loadID = nil
        defer { mutation = nil }
        if case .block(let person) = change {
            guard let currentFriends = await client.friends(simpleMode: configuration.friendsAreSimple),
                  whileCurrent(), !Task.isCancelled else { return false }
            list = currentFriends
            guard currentFriends.friends.contains(where: { $0.person == person }) else { return false }
        }
        let latest = await client.blockedUsers()
        guard whileCurrent(), !Task.isCancelled else { return false }
        guard let latest else {
            needsBlockRefresh = true
            return false
        }
        adoptBlockedUsers(latest)
        guard latest.contains(change.id) != change.blocks else { return false }
        needsBlockRefresh = true
        guard await client.updateBlock(change), whileCurrent(), !Task.isCancelled,
              let updated = await client.blockedUsers(), whileCurrent(), !Task.isCancelled,
              updated.contains(change.id) == change.blocks else { return false }
        adoptBlockedUsers(updated)
        needsBlockRefresh = false
        return true
    }

    func hasUnconfirmedDirectBlock(_ target: AchievementDirectBlock) -> Bool {
        unconfirmedDirectBlocks.contains(target.userID)
    }

    func beginDirectBlock(_ target: AchievementDirectBlock, client: AchievementsClient, configuration: AchievementConfiguration,
                          whileCurrent: () -> Bool) async -> AchievementDirectBlockResult {
        guard configuration.showsFriends, !isUpdating, !privacy.needsRefresh, !needsBlockRefresh,
              whileCurrent(), !Task.isCancelled else { return .unavailable }
        guard !hasUnconfirmedDirectBlock(target) else { return .unconfirmed }
        mutation = .changingBlock
        blockLoadID = nil
        defer { mutation = nil }

        let viewer = client.server.session.userID
        guard let membership = await client.messageConversation(target.thread.id), whileCurrent(), !Task.isCancelled,
              membership.matches(target.thread, viewer: viewer),
              let directory = await client.friendDirectory(), whileCurrent(), !Task.isCancelled,
              directory.people.contains(where: { $0.id == target.userID && $0.name == target.name }),
              let latest = await client.blockedUsers(), whileCurrent(), !Task.isCancelled else { return .unavailable }
        adoptBlockedUsers(latest)
        if latest.contains(target.userID) { return .confirmed(latest) }

        unconfirmedDirectBlocks.insert(target.userID)
        _ = await client.updateBlock(.direct(target))
        guard whileCurrent(), !Task.isCancelled,
              let updated = await client.blockedUsers(), whileCurrent(), !Task.isCancelled else { return .unconfirmed }
        adoptBlockedUsers(updated)
        return updated.contains(target.userID) ? .confirmed(updated) : .unconfirmed
    }

    func checkDirectBlock(_ target: AchievementDirectBlock, client: AchievementsClient, configuration: AchievementConfiguration,
                          whileCurrent: () -> Bool) async -> AchievementDirectBlockResult {
        guard configuration.showsFriends, !isUpdating, whileCurrent(), !Task.isCancelled else { return .unavailable }
        mutation = .changingBlock
        blockLoadID = nil
        defer { mutation = nil }
        let viewer = client.server.session.userID
        guard let membership = await client.messageConversation(target.thread.id), whileCurrent(), !Task.isCancelled,
              membership.matches(target.thread, viewer: viewer),
              let latest = await client.blockedUsers(), whileCurrent(), !Task.isCancelled else { return .unconfirmed }
        adoptBlockedUsers(latest)
        unconfirmedDirectBlocks.remove(target.userID)
        return latest.contains(target.userID) ? .confirmed(latest) : .notBlocked
    }

    private func adoptBlockedUsers(_ latest: AchievementBlockedUsers) {
        blocked = latest
        unconfirmedDirectBlocks.subtract(latest.ids)
    }

    func changePrivacy(_ option: AchievementFriendPrivacy.Option, to enabled: Bool, client: AchievementsClient,
                       configuration: AchievementConfiguration, whileCurrent: () -> Bool) async {
        guard !isUpdating, !needsBlockRefresh else { return }
        mutation = .savingPrivacy
        defer { mutation = nil }
        await privacy.set(option, to: enabled, client: client, configuration: configuration, whileCurrent: whileCurrent)
    }

    func canRemove(_ removal: AchievementFriendRemoval, configuration: AchievementConfiguration) -> Bool {
        configuration.showsFriends && !configuration.friendsAreSimple && !isUpdating && !needsRefresh
            && list?.confirms(removal) == true
    }

    func remove(_ removal: AchievementFriendRemoval, client: AchievementsClient, configuration: AchievementConfiguration,
                whileCurrent: () -> Bool) async -> Bool {
        guard whileCurrent(), !Task.isCancelled, canRemove(removal, configuration: configuration) else { return false }
        let person = removal.person
        mutation = .removing
        loadID = nil
        defer { mutation = nil }

        // The plugin's DELETE clears any relationship for the pair. Check
        // that the exact confirmed relationship still exists before sending it.
        let refreshed = await client.friends()
        guard whileCurrent(), !Task.isCancelled else { return false }
        guard let refreshed else {
            needsRefresh = true
            return false
        }
        list = refreshed
        guard refreshed.confirms(removal) else { return false }

        needsRefresh = true
        guard await client.removeFriend(person.userID), whileCurrent(), !Task.isCancelled,
              let updated = await client.friends(), whileCurrent(), !Task.isCancelled,
              updated.confirmsRemoval(of: person) else { return false }
        list = updated
        needsRefresh = false
        return true
    }

    enum SendResult: Equatable { case sent, friends, failed }

    func send(_ person: AchievementDirectoryPerson, client: AchievementsClient, configuration: AchievementConfiguration,
              whileCurrent: () -> Bool) async -> SendResult {
        let viewer = AchievementFriendRequest.key(for: client.server.session.userID)
        guard whileCurrent(), !Task.isCancelled, configuration.showsFriends, !configuration.friendsAreSimple,
              !isUpdating, !needsRefresh, let list, !list.simpleMode, person.id != viewer,
              !list.relatedUserIDs.contains(person.id) else { return .failed }
        mutation = .sending
        loadID = nil
        defer { mutation = nil }

        // Sending to an incoming request would accept it. Recheck both the
        // relationship and the plugin's visibility filter before writing.
        async let refreshed = client.friends()
        async let checkedDirectory = client.friendDirectory()
        let (relationships, directory) = await (refreshed, checkedDirectory)
        guard whileCurrent(), !Task.isCancelled, let relationships else { return .failed }
        self.list = relationships
        guard !relationships.simpleMode, !relationships.relatedUserIDs.contains(person.id),
              directory?.people.contains(person) == true else { return .failed }

        needsRefresh = true
        guard await client.sendFriend(person.userID), whileCurrent(), !Task.isCancelled,
              let updated = await client.friends(), whileCurrent(), !Task.isCancelled else { return .failed }
        if updated.outgoing.contains(where: { $0.id == person.id }) {
            self.list = updated
            needsRefresh = false
            return .sent
        }
        if !updated.simpleMode, updated.friends.contains(where: { $0.id == person.id }) {
            self.list = updated
            needsRefresh = false
            return .friends
        }
        return .failed
    }
}

struct AchievementFriendsView: View {
    let client: AchievementsClient
    let configuration: AchievementConfiguration
    let profileScope: AchievementProfileScope
    let state: AchievementFriendsState
    @Environment(Accounts.self) private var accounts
    @Environment(\.locale) private var locale
    @AppStorage(AchievementFriendsShortcuts.storageKey) private var shortcutData = Data()
    @State private var pending: AchievementFriendRequest?
    @State private var hasLoaded = false
    @State private var showsConfirmation = false
    @State private var removal: AchievementFriendRemoval?

    var body: some View {
        Group {
            if !allowsProfile {
                ContentUnavailableView("Friends Unavailable", systemImage: "person.2")
            } else if let list = state.list {
                friendsList(list)
            } else if hasLoaded {
                ContentUnavailableView {
                    Label("Friends Unavailable", systemImage: "person.2")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading Friends")
            }
        }
        .navigationTitle("Friends")
        .task { await load() }
        .alert("Accept friend request?", isPresented: $showsConfirmation, presenting: pending) { person in
            Button("Accept") {
                pending = nil
                Task { await state.accept(person, client: client, configuration: configuration, whileCurrent: { allowsProfile }) }
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { person in
            Text("\(person.name) wants to be friends")
        }
        .friendRemovalAlert($removal) { removal in
            Task { _ = await state.remove(removal, client: client, configuration: configuration, whileCurrent: { allowsProfile }) }
        }
    }

    private var allowsProfile: Bool { configuration.showsFriends && profileScope.allows(in: accounts) }

    private var showsShortcut: Binding<Bool> {
        let accountID = profileScope.session.accountID
        return Binding {
            AchievementFriendsShortcuts(data: shortcutData).showsShortcut(for: accountID)
        } set: { enabled in
            guard allowsProfile else { return }
            var shortcuts = AchievementFriendsShortcuts(data: shortcutData)
            shortcuts.set(enabled, for: accountID)
            shortcutData = shortcuts.data
        }
    }

    private func friendsList(_ list: AchievementFriendsList) -> some View {
        List {
            if list.friends.isEmpty {
                Label("No Friends Yet", systemImage: "person.2")
            } else {
                let online = list.friends.filter(\.online)
                let offline = list.friends.filter { !$0.online }
                if !online.isEmpty { Section("Online") { ForEach(online, content: friendDestination) } }
                if !offline.isEmpty { Section("Offline") { ForEach(offline, content: friendDestination) } }
            }
            if !list.simpleMode {
                NavigationLink {
                    AchievementFindPeopleView(client: client, configuration: configuration,
                                              profileScope: profileScope, friends: state)
                } label: {
                    Label("Add friends", systemImage: "person.badge.plus")
                }
                .accessibilityIdentifier("achievements.friends.add")
                if list.incoming.isEmpty && list.outgoing.isEmpty {
                    Section("Friend requests") { Text("No friend requests.").foregroundStyle(.secondary) }
                }
                if !list.incoming.isEmpty {
                    Section("Waiting for you") {
                        ForEach(list.incoming) { person in
                            HStack {
                                Text(person.name)
                                Spacer()
                                Button("Accept") {
                                    pending = person
                                    showsConfirmation = true
                                }
                                .disabled(!state.canAccept(person, configuration: configuration))
                                .accessibilityIdentifier("achievements.friends.accept.\(person.id)")
                                removalButton(.decline(person), identifier: "achievements.friends.decline.\(person.id)")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                if !list.outgoing.isEmpty {
                    Section("Sent by you") {
                        ForEach(list.outgoing) { person in
                            HStack {
                                Text(person.name)
                                Spacer()
                                removalButton(.cancel(person), identifier: "achievements.friends.cancel.\(person.id)")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            if state.isAccepting {
                ProgressView("Accepting Friend Request")
            } else if state.isRemoving {
                ProgressView("Updating Friends")
            } else if state.needsRefresh {
                Section {
                    Text("Moonfin couldn’t confirm the change. Refresh Friends to check its status.")
                    Button("Try Again") { Task { await load() } }
                }
            }
            Section {
                NavigationLink {
                    AchievementMessagesView(client: client, configuration: configuration, profileScope: profileScope,
                                            delivery: state.messageDelivery, groupCreation: state.groupCreation, groupInfo: state.groupInfo,
                                            blockState: state)
                } label: {
                    Label("Messages", systemImage: "bubble.left.and.bubble.right")
                }
                .accessibilityIdentifier("achievements.friends.messages")
                NavigationLink {
                    AchievementFriendPrivacyView(client: client, configuration: configuration,
                                                 profileScope: profileScope, friends: state)
                } label: {
                    Label("Privacy", systemImage: "lock.shield")
                }
                .accessibilityIdentifier("achievements.friends.privacy")
                Toggle("Show Friends Button", isOn: showsShortcut)
                    .accessibilityIdentifier("achievements.friends.showShortcut")
            }
        }
        .refreshable { await load() }
    }

    private func removalButton(_ action: AchievementFriendRemoval, identifier: String) -> some View {
        Button(role: .destructive) { removal = action } label: { action.buttonTitle }
            .disabled(!state.canRemove(action, configuration: configuration))
            .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func friendDestination(_ friend: AchievementFriend) -> some View {
        if AchievementDirectoryPerson.isValid(friend.person.userID) {
            NavigationLink {
                AchievementFriendCardView(target: friend.id, client: client, configuration: configuration,
                                          profileScope: profileScope, friends: state)
            } label: {
                friendRow(friend)
            }
            .accessibilityIdentifier("achievements.friends.card.\(friend.id)")
        } else {
            friendRow(friend)
        }
    }

    private func friendRow(_ friend: AchievementFriend) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(friend.person.name)
            Group {
                if let title = friend.nowPlaying?.title {
                    Text("Watching \(title)")
                } else if let title = friend.lastWatched?.title {
                    Text("Last watched \(title)")
                } else if !friend.online, let lastSeen = friend.lastSeen {
                    Text("Last seen \(lastSeen.formatted(.relative(presentation: .named).locale(locale)))")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("achievements.friends.friend.\(friend.id)")
    }

    private func load() async {
        await state.load(client: client, configuration: configuration, whileCurrent: { allowsProfile })
        if allowsProfile && !Task.isCancelled { hasLoaded = true }
    }
}

private extension AchievementFriendRemoval {
    var buttonTitle: Text {
        switch self {
        case .decline: Text("Decline")
        case .cancel: Text("Cancel request")
        case .remove: Text("Remove friend")
        }
    }

    var confirmationTitle: LocalizedStringKey {
        switch self {
        case .decline: "Decline friend request?"
        case .cancel: "Cancel friend request?"
        case .remove: "Remove friend?"
        }
    }

    var confirmationMessage: LocalizedStringKey {
        switch self {
        case .decline(let person): "Decline the friend request from \(person.name)?"
        case .cancel(let person): "Take back the request you sent to \(person.name)?"
        case .remove(let person): "Remove \(person.name) from your friends? You can add them again later."
        }
    }
}

extension View {
    func friendRemovalAlert(_ selection: Binding<AchievementFriendRemoval?>,
                            confirm: @escaping (AchievementFriendRemoval) -> Void) -> some View {
        let presented = Binding(get: { selection.wrappedValue != nil }, set: { if !$0 { selection.wrappedValue = nil } })
        return alert(selection.wrappedValue?.confirmationTitle ?? "Remove friend?", isPresented: presented,
                     presenting: selection.wrappedValue) { action in
            Button(role: .destructive) { confirm(action) } label: { action.buttonTitle }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            Text(action.confirmationMessage)
        }
    }
}
