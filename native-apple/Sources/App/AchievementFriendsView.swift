import SwiftUI

@MainActor
@Observable
final class AchievementFriendsState {
    private(set) var list: AchievementFriendsList?
    private(set) var isAccepting = false
    private(set) var needsRefresh = false
    private var loadID: UUID?

    func load(client: AchievementsClient, configuration: AchievementConfiguration, whileCurrent: () -> Bool) async {
        guard configuration.showsFriends, whileCurrent(), !Task.isCancelled, !isAccepting else { return }
        let id = UUID()
        loadID = id
        guard let updated = await client.friends(simpleMode: configuration.friendsAreSimple),
              loadID == id, whileCurrent(), !Task.isCancelled else { return }
        list = updated
        needsRefresh = false
    }

    func canAccept(_ person: AchievementFriendRequest, configuration: AchievementConfiguration) -> Bool {
        configuration.showsFriends && !configuration.friendsAreSimple && !isAccepting && !needsRefresh
            && list?.simpleMode == false && list?.incoming.contains(person) == true
    }

    func accept(_ person: AchievementFriendRequest, client: AchievementsClient, configuration: AchievementConfiguration,
                whileCurrent: () -> Bool) async {
        guard whileCurrent(), !Task.isCancelled, canAccept(person, configuration: configuration) else { return }
        loadID = nil
        isAccepting = true
        defer { isAccepting = false }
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
                if !online.isEmpty { Section("Online") { ForEach(online, content: friendRow) } }
                if !offline.isEmpty { Section("Offline") { ForEach(offline, content: friendRow) } }
            }
            if !list.simpleMode {
                if list.incoming.isEmpty && list.outgoing.isEmpty {
                    Section("Friend requests") { Text("No friend requests.").foregroundStyle(.secondary) }
                }
                if !list.incoming.isEmpty {
                    Section("Waiting for you") {
                        ForEach(list.incoming) { person in
                            Button {
                                pending = person
                                showsConfirmation = true
                            } label: {
                                LabeledContent(person.name) { Text("Accept") }
                            }
                            .disabled(!state.canAccept(person, configuration: configuration))
                            .accessibilityIdentifier("achievements.friends.accept.\(person.id)")
                        }
                    }
                }
                if !list.outgoing.isEmpty {
                    Section("Sent by you") {
                        ForEach(list.outgoing) { person in LabeledContent(person.name) { Text("Pending") } }
                    }
                }
            }
            if state.isAccepting {
                ProgressView("Accepting Friend Request")
            } else if state.needsRefresh {
                Section {
                    Text("Moonfin couldn’t confirm the friend request. Refresh Friends to check its status.")
                    Button("Try Again") { Task { await load() } }
                }
            }
            Section {
                Toggle("Show Friends Button", isOn: showsShortcut)
                    .accessibilityIdentifier("achievements.friends.showShortcut")
            }
        }
        .refreshable { await load() }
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
