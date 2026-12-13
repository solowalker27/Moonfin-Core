import SwiftUI

@MainActor
@Observable
final class AchievementDirectoryState {
    private(set) var directory: AchievementFriendDirectory?
    private(set) var hasLoaded = false
    private var loadID: UUID?

    func load(whileCurrent: () -> Bool, fetch: () async -> AchievementFriendDirectory?) async {
        guard whileCurrent(), !Task.isCancelled else { return }
        let id = UUID()
        loadID = id
        let updated = await fetch()
        guard loadID == id, whileCurrent(), !Task.isCancelled else { return }
        directory = updated
        hasLoaded = true
    }
}

struct AchievementFindPeopleView: View {
    let client: AchievementsClient
    let configuration: AchievementConfiguration
    let profileScope: AchievementProfileScope
    let friends: AchievementFriendsState
    @Environment(Accounts.self) private var accounts
    @State private var state = AchievementDirectoryState()
    @State private var open = true
    @State private var query = ""
    #if os(iOS)
    @State private var presentsSearch = false
    #endif
    @State private var selection: AchievementDirectoryPerson?
    @State private var confirmsSend = false
    @State private var receipt: (person: AchievementDirectoryPerson, result: AchievementFriendsState.SendResult)?

    var body: some View {
        Group {
            if !allowsSearch {
                ContentUnavailableView("People Search Unavailable", systemImage: "person.badge.plus")
            } else if let directory = state.directory {
                searchResults(directory)
            } else if state.hasLoaded {
                ContentUnavailableView {
                    Label("People Search Unavailable", systemImage: "person.badge.plus")
                } actions: {
                    Button("Try Again") { Task { await reload() } }
                }
            } else {
                ProgressView("Loading People")
            }
        }
        .navigationTitle("Add friends")
        .onAppear { open = true }
        .onDisappear { open = false }
        .task { await loadDirectory() }
        .alert("Send friend request?", isPresented: $confirmsSend, presenting: selection) { person in
            Button("Send Request") {
                selection = nil
                Task { await send(person) }
            }
            Button("Cancel", role: .cancel) { selection = nil }
        } message: { person in
            Text(person.name)
        }
    }

    private var allowsSearch: Bool {
        configuration.showsFriends && !configuration.friendsAreSimple && friends.list?.simpleMode == false
            && profileScope.allows(in: accounts)
    }

    private func matches(_ directory: AchievementFriendDirectory) -> [AchievementDirectoryPerson] {
        directory.candidates(matching: query, relationships: friends.list, viewer: profileScope.session.userID)
    }

    private func searchResults(_ directory: AchievementFriendDirectory) -> some View {
        let candidates = matches(directory)
        let results = List {
            if friends.isSending {
                ProgressView("Sending Friend Request")
            } else if let receipt {
                switch receipt.result {
                case .sent: Text("Request sent to \(receipt.person.name)")
                case .friends: Text("You’re now friends with \(receipt.person.name).")
                case .failed:
                    Section {
                        Text("Moonfin couldn’t confirm the friend request.")
                        Button("Try Again") { Task { await reload() } }
                    }
                }
            }
            if candidates.isEmpty {
                Text("No one matches that name.").foregroundStyle(.secondary)
            }
            ForEach(candidates) { person in
                Button {
                    selection = person
                    confirmsSend = true
                } label: {
                    Label(person.name, systemImage: "person.badge.plus")
                }
                .disabled(friends.isUpdating || friends.needsRefresh)
                .accessibilityIdentifier("achievements.friends.candidate.\(person.id)")
            }
        }
        .refreshable { await reload() }
        #if os(iOS)
        return results.searchable(text: $query, isPresented: $presentsSearch,
                                  placement: .navigationBarDrawer(displayMode: .always), prompt: "Search people")
        #else
        return results.searchable(text: $query, prompt: "Search people")
        #endif
    }

    private func send(_ person: AchievementDirectoryPerson) async {
        guard allowsSearch, open, let directory = state.directory, matches(directory).contains(person) else { return }
        let result = await friends.send(person, client: client, configuration: configuration, whileCurrent: { allowsSearch && open })
        guard allowsSearch, open, !Task.isCancelled else { return }
        receipt = (person, result)
        if result != .failed {
            #if os(iOS)
            presentsSearch = false
            #endif
            query = ""
        }
    }

    private func reload() async {
        guard allowsSearch, open, !friends.isUpdating else { return }
        receipt = nil
        await friends.load(client: client, configuration: configuration, whileCurrent: { allowsSearch && open })
        await loadDirectory()
    }

    private func loadDirectory() async {
        await state.load(whileCurrent: { allowsSearch && open }) { await client.friendDirectory() }
    }
}
