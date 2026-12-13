import SwiftUI

@MainActor
@Observable
final class AchievementFriendCardState {
    private(set) var profile: AchievementPublicFriendProfile?
    private(set) var hasLoaded = false
    private var requestID: UUID?

    func load(target: String, whileCurrent: () -> Bool, fetch: () async -> AchievementPublicFriendProfile?) async {
        guard whileCurrent(), !Task.isCancelled else { return }
        let request = UUID()
        requestID = request
        profile = nil
        hasLoaded = false
        let result = await fetch()
        guard requestID == request, whileCurrent(), !Task.isCancelled else { return }
        profile = result.flatMap { $0.matches(target) ? $0 : nil }
        hasLoaded = true
    }
}

struct AchievementFriendCardView: View {
    let target: String
    let client: AchievementsClient
    let configuration: AchievementConfiguration
    let profileScope: AchievementProfileScope
    let friends: AchievementFriendsState
    @Environment(Accounts.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.catalogOpenFullDetails) private var openDetails
    @Environment(\.locale) private var locale
    @State private var state = AchievementFriendCardState()
    @State private var open = true
    @State private var loadingMedia = false
    @State private var mediaUnavailable = false
    @State private var removal: AchievementFriendRemoval?
    @State private var blockChange: AchievementBlockChange?

    var body: some View {
        Group {
            if let friend = currentFriend {
                card(for: friend)
                    .navigationTitle(friend.person.name)
            } else {
                ContentUnavailableView("Profile Unavailable", systemImage: "person.crop.circle.badge.exclamationmark")
                    .navigationTitle("Friend")
            }
        }
        .onAppear { open = true }
        .onDisappear { open = false }
        .task(id: currentFriend?.person.userID) { await load() }
        .task(id: currentFriend?.person.userID) { await loadBlocked() }
        .alert("Couldn’t Open Title", isPresented: $mediaUnavailable) { Button("OK", role: .cancel) {} }
        .friendRemovalAlert($removal) { removal in Task { await remove(removal) } }
        .friendBlockAlert($blockChange) { action in
            Task { _ = await friends.updateBlock(action, client: client, configuration: configuration, whileCurrent: { isCurrent }) }
        }
    }

    private var currentFriend: AchievementFriend? {
        guard configuration.showsFriends, profileScope.allows(in: accounts) else { return nil }
        return friends.list?.friends.first { $0.id == target }
    }

    private func card(for friend: AchievementFriend) -> some View {
        List {
            if let title = state.profile?.customTitle {
                Label(title, systemImage: "person.crop.circle.fill")
                    .font(.title3.weight(.semibold))
            }
            if let media = friend.nowPlaying, let title = media.title {
                if let itemID = media.id, AchievementDirectoryPerson.isValid(itemID), openDetails != nil {
                    Button {
                        Task { await openMedia(itemID) }
                    } label: {
                        Label {
                            Text("Open \(title)")
                        } icon: {
                            if loadingMedia { ProgressView() } else { Image(systemName: "play.circle") }
                        }
                    }
                    .disabled(loadingMedia)
                    .accessibilityIdentifier("achievements.friendCard.openMedia")
                } else {
                    Label("Watching \(title)", systemImage: "play.circle")
                }
            } else if let title = friend.lastWatched?.title {
                Label("Last watched \(title)", systemImage: "clock")
            }
            if let profile = state.profile {
                achievementSummary(profile)
            } else if state.hasLoaded || !configuration.showsPublicProfiles {
                Label("Profile Unavailable", systemImage: "lock")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("Loading Profile")
            }
            if friends.list?.simpleMode == false && !configuration.friendsAreSimple {
                Section {
                    let action = AchievementFriendRemoval.remove(friend.person)
                    Button("Remove friend", role: .destructive) { removal = action }
                        .disabled(!friends.canRemove(action, configuration: configuration))
                        .accessibilityIdentifier("achievements.friendCard.remove")
                }
            }
            if let blocked = friends.blocked, AchievementDirectoryPerson.isValid(friend.person.userID) {
                let action: AchievementBlockChange = blocked.contains(friend.id)
                    ? .unblock(id: friend.person.userID, name: friend.person.name) : .block(friend.person)
                Section {
                    Button(role: action.blocks ? .destructive : nil) { blockChange = action } label: { action.buttonTitle }
                        .disabled(!friends.canUpdateBlock(action, configuration: configuration))
                        .accessibilityIdentifier(action.blocks ? "achievements.friendCard.block" : "achievements.friendCard.unblock")
                }
            }
            if friends.isChangingBlock {
                ProgressView("Updating Blocked Users")
            } else if friends.needsBlockRefresh {
                Section {
                    Text("Moonfin couldn’t confirm the change. Refresh blocked users to check its status.")
                    Button("Try Again") { Task { await loadBlocked() } }
                }
            }
            if friends.privacy.needsRefresh, friends.blocked != nil {
                Section {
                    Text("Refresh your Friends privacy settings before changing who’s blocked.")
                    Button("Refresh Privacy") {
                        Task { await friends.privacy.load(client: client, configuration: configuration, whileCurrent: { isCurrent }) }
                    }
                }
            }
            if friends.isRemoving {
                ProgressView("Updating Friends")
            } else if friends.needsRefresh {
                Section {
                    Text("Moonfin couldn’t confirm the change. Refresh Friends to check its status.")
                    Button("Try Again") { Task { await refreshFriends() } }
                }
            }
        }
    }

    @ViewBuilder
    private func achievementSummary(_ profile: AchievementPublicFriendProfile) -> some View {
        Section("Achievements") {
            if let unlocked = profile.unlocked, let total = profile.total {
                Text("\(unlocked.formatted()) of \(total.formatted()) badges")
            }
            if let completion = profile.completion {
                LabeledContent("Completion") {
                    Text(completion.formatted(.percent.precision(.fractionLength(1)).locale(locale)))
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("achievements.friendCard.completion")
            }
            if let score = profile.score {
                LabeledContent("Score", value: score.formatted())
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("achievements.friendCard.score")
            }
            if let streak = profile.bestWatchStreak {
                LabeledContent("Best Watch Streak", value: streak.formatted())
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("achievements.friendCard.bestStreak")
            }
        }
        if !profile.equipped.isEmpty {
            Section("Equipped Badges") {
                ForEach(Array(profile.equipped.enumerated()), id: \.offset) { _, badge in
                    LabeledContent {
                        if !badge.rarity.isEmpty { Text(badge.rarity) }
                    } label: {
                        Label(badge.title, systemImage: badge.symbol)
                    }
                }
            }
        }
    }

    private func load() async {
        guard let friend = currentFriend else { return }
        let person = friend.person
        await state.load(target: person.userID, whileCurrent: { open && currentFriend?.id == person.id }) {
            guard configuration.showsPublicProfiles else { return nil }
            return await client.friendCard(person.userID)
        }
    }

    private var isCurrent: Bool { open && profileScope.allows(in: accounts) }

    private func remove(_ removal: AchievementFriendRemoval) async {
        guard currentFriend?.person == removal.person else { return }
        if await friends.remove(removal, client: client, configuration: configuration, whileCurrent: { isCurrent }), isCurrent {
            dismiss()
        }
    }

    private func refreshFriends() async {
        await friends.load(client: client, configuration: configuration, whileCurrent: { isCurrent })
        if isCurrent, currentFriend == nil { dismiss() }
    }

    private func loadBlocked() async {
        guard currentFriend != nil else { return }
        await friends.loadBlocked(client: client, configuration: configuration, whileCurrent: { isCurrent })
    }

    private func openMedia(_ id: String) async {
        guard !loadingMedia, open, currentFriend?.nowPlaying?.id == id, let openDetails else { return }
        loadingMedia = true
        defer { loadingMedia = false }
        let item = await client.friendMedia(id)
        guard open, !Task.isCancelled, currentFriend?.nowPlaying?.id == id else { return }
        if let item { openDetails(item) } else { mediaUnavailable = true }
    }
}
