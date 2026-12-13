import Foundation
import Observation

@MainActor
@Observable
final class AchievementDirectChatState {
    struct Destination {
        let inbox: AchievementMessagesInbox
        let thread: AchievementMessageThread
    }

    enum Resolution { case show(Destination), needsConfirmation, unavailable }

    let messages = AchievementMessagesState()
    private(set) var isResolving = false

    func resolve(_ friend: AchievementFriendRequest, explicitlyStarting: Bool, client: AchievementsClient,
                 configuration: AchievementConfiguration, whileCurrent: () -> Bool) async -> Resolution {
        let viewer = AchievementFriendRequest.key(for: client.server.session.userID)
        guard !isResolving, configuration.showsFriends, whileCurrent(), !Task.isCancelled,
              AchievementDirectoryPerson.isValid(friend.userID), viewer != friend.id else { return .unavailable }
        isResolving = true
        defer { isResolving = false }

        let friends = await client.friends(simpleMode: configuration.friendsAreSimple)
        guard whileCurrent(), !Task.isCancelled, friends?.friends.contains(where: { $0.person == friend }) == true else {
            return .unavailable
        }
        async let blockedRequest = client.blockedUsers()
        async let directoryRequest = client.friendDirectory()
        async let listRequest = client.messageThreads()
        let (blocked, directory, list) = await (blockedRequest, directoryRequest, listRequest)
        guard whileCurrent(), !Task.isCancelled, let blocked, !blocked.contains(friend.id), let list else { return .unavailable }
        let names = AchievementMessagesInbox.names(from: directory, excluding: client.server.session.userID)
        guard names[friend.id] != nil else { return .unavailable }
        let matching = list.threads.filter { $0.directPartnerID == friend.id }
        if matching.count == 1, let existing = matching.first {
            return show(existing, in: list, names: names, blocked: blocked, unlisted: false)
        }
        guard matching.isEmpty, list.canLocateDirects else { return .unavailable }
        guard explicitlyStarting else { return .needsConfirmation }

        // This legacy request is the only provider entry point for a new DM.
        // It can also mark a conversation read if one appeared after the check.
        guard let started = await client.startDirectConversation(friend.userID), whileCurrent(), !Task.isCancelled,
              let conversation = await client.messageConversation(started.id), whileCurrent(), !Task.isCancelled,
              conversation.id == started.id, conversation.type == .dm,
              Set(conversation.participantIds.map(AchievementFriendRequest.key(for:))) == Set([viewer, friend.id]),
              let latest = await client.messageThreads(), whileCurrent(), !Task.isCancelled, latest.canLocateDirects else {
            return .unavailable
        }
        let freshMatches = latest.threads.filter { $0.directPartnerID == friend.id }
        if freshMatches.count == 1, let thread = freshMatches.first, thread.id == started.id {
            return show(thread, in: latest, names: names, blocked: blocked, unlisted: false)
        }
        guard freshMatches.isEmpty, started.isEmpty, !latest.threads.contains(where: { $0.id == started.id }) else { return .unavailable }
        return show(AchievementMessageThread(emptyDirectID: started.id, partner: friend.id), in: latest,
                    names: names, blocked: blocked, unlisted: true)
    }

    private func show(_ thread: AchievementMessageThread, in list: AchievementMessageThreadList,
                      names: [String: String], blocked: AchievementBlockedUsers, unlisted: Bool) -> Resolution {
        let inbox = AchievementMessagesInbox(threads: list.threads + (unlisted ? [thread] : []), names: names, blocked: blocked)
        messages.installDirectInbox(inbox, unlisted: unlisted ? thread : nil)
        return .show(Destination(inbox: inbox, thread: thread))
    }
}
