import SwiftUI

struct AchievementBlockedUsers: Decodable, Sendable {
    let ids: [String]

    private enum CodingKeys: String, CodingKey { case ids = "Blocked" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try values.decode([String].self, forKey: .ids)
        var seen = Set<String>()
        ids = raw.filter(AchievementDirectoryPerson.isValid).map(AchievementFriendRequest.key(for:))
            .filter { seen.insert($0).inserted }
    }

    private init(ids: [String]) { self.ids = ids }

    func contains(_ id: String) -> Bool { ids.contains(AchievementFriendRequest.key(for: id)) }

    func excluding(_ userID: String) -> Self {
        Self(ids: ids.filter { $0 != AchievementFriendRequest.key(for: userID) })
    }
}

struct AchievementDirectBlock: Sendable {
    let thread: AchievementMessageThread
    let userID: String
    let name: String

    init?(thread: AchievementMessageThread, name: String) {
        guard thread.kind == .dm, let partner = thread.directPartnerID, thread.participantIDs == [partner],
              AchievementDirectoryPerson.isValid(partner), !name.isEmpty else { return nil }
        self.thread = thread
        userID = partner
        self.name = name
    }
}

enum AchievementDirectBlockResult {
    case confirmed(AchievementBlockedUsers)
    case unconfirmed
    case notBlocked
    case unavailable
}

enum AchievementBlockChange: Sendable {
    case block(AchievementFriendRequest)
    case direct(AchievementDirectBlock)
    case unblock(id: String, name: String?)

    var id: String {
        switch self {
        case .block(let person): person.userID
        case .direct(let partner): partner.userID
        case .unblock(let id, _): id
        }
    }

    var blocks: Bool {
        if case .unblock = self { return false }
        return true
    }

    var buttonTitle: Text { blocks ? Text("Block") : Text("Unblock") }

    fileprivate var confirmationTitle: LocalizedStringKey {
        switch self {
        case .block(let person): "Block \(person.name)?"
        case .direct(let partner): "Block \(partner.name)?"
        case .unblock(_, let name):
            if let name { "Unblock \(name)?" } else { "Unblock this account?" }
        }
    }
}

extension View {
    func friendBlockAlert(_ selection: Binding<AchievementBlockChange?>,
                          confirm: @escaping (AchievementBlockChange) -> Void) -> some View {
        let presented = Binding(get: { selection.wrappedValue != nil }, set: { if !$0 { selection.wrappedValue = nil } })
        return alert(selection.wrappedValue?.confirmationTitle ?? "Blocked users", isPresented: presented,
                     presenting: selection.wrappedValue) { action in
            Button(role: action.blocks ? .destructive : nil) { confirm(action) } label: { action.buttonTitle }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            if action.blocks {
                Text("Neither of you can send the other a direct message. Shared group chats stay open.")
            }
        }
    }
}

struct AchievementBlockedUsersView: View {
    let client: AchievementsClient
    let configuration: AchievementConfiguration
    let profileScope: AchievementProfileScope
    let friends: AchievementFriendsState
    @Environment(Accounts.self) private var accounts
    @State private var hasLoaded = false
    @State private var names: [String: String] = [:]
    @State private var nameRequest: UUID?
    @State private var selection: AchievementBlockChange?

    var body: some View {
        Group {
            if !allowsProfile {
                ContentUnavailableView("Blocked Users Unavailable", systemImage: "hand.raised.slash")
            } else if let blocked = friends.blocked {
                blockedList(blocked)
            } else if hasLoaded {
                ContentUnavailableView {
                    Label("Blocked Users Unavailable", systemImage: "hand.raised.slash")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading Blocked Users")
            }
        }
        .navigationTitle("Blocked users")
        .task { await load() }
        .friendBlockAlert($selection) { action in
            Task { _ = await friends.updateBlock(action, client: client, configuration: configuration, whileCurrent: { allowsProfile }) }
        }
    }

    private var allowsProfile: Bool { configuration.showsFriends && profileScope.allows(in: accounts) }

    private func blockedList(_ blocked: AchievementBlockedUsers) -> some View {
        List {
            if blocked.ids.isEmpty {
                Label("No Blocked Users", systemImage: "hand.raised.slash")
                    .foregroundStyle(.secondary)
            }
            ForEach(blocked.ids, id: \.self) { id in
                let name = names[id]
                let action = AchievementBlockChange.unblock(id: id, name: name)
                let label = name.map { Text($0) } ?? Text("Blocked account")
                Button { selection = action } label: {
                    LabeledContent { Text("Unblock") } label: { label }
                }
                .disabled(!friends.canUpdateBlock(action, configuration: configuration))
                .accessibilityLabel(label)
                .accessibilityHint("Unblock")
                .accessibilityIdentifier("achievements.friends.blocked.unblock")
            }
            if friends.isChangingBlock {
                ProgressView("Updating Blocked Users")
            } else if friends.needsBlockRefresh {
                Section {
                    Text("Moonfin couldn’t confirm the change. Refresh blocked users to check its status.")
                    Button("Try Again") { Task { await load() } }
                }
            } else if friends.privacy.needsRefresh {
                Section {
                    Text("Refresh your Friends privacy settings before changing who’s blocked.")
                    Button("Refresh Privacy") { Task { await refreshPrivacy() } }
                }
            }
        }
        .refreshable { await load() }
    }

    private func load() async {
        guard allowsProfile, !Task.isCancelled else { return }
        let request = UUID()
        nameRequest = request
        names = [:]
        await friends.loadBlocked(client: client, configuration: configuration, whileCurrent: { allowsProfile })
        guard allowsProfile, !Task.isCancelled, request == nameRequest else { return }
        hasLoaded = true
        guard let blocked = friends.blocked, !blocked.ids.isEmpty,
              let directory = await client.friendDirectory(), allowsProfile, !Task.isCancelled, request == nameRequest else { return }
        names = Dictionary(uniqueKeysWithValues: directory.people.filter { blocked.contains($0.id) }.map { ($0.id, $0.name) })
    }

    private func refreshPrivacy() async {
        await friends.privacy.load(client: client, configuration: configuration, whileCurrent: { allowsProfile })
    }
}
