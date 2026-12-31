import CoreFoundation
import SwiftUI

struct AchievementFriendPrivacy: Sendable {
    enum Option: String, CaseIterable, Identifiable, Sendable {
        case appearOffline = "AppearOffline"
        case hideNowPlaying = "HideNowPlaying"
        case hideLastWatched = "HideLastWatched"
        case messageNotifications = "MessageNotifications"

        var id: String { rawValue }
    }

    private let data: Data
    private let values: [Option: Bool]

    init(data: Data) throws {
        guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        var advertised: [Option: Bool] = [:]
        for option in Option.allCases {
            if let value = document[option.rawValue] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() {
                advertised[option] = value.boolValue
            }
        }
        guard !advertised.isEmpty else { throw MediaServerError.invalidResponse }
        self.data = data
        values = advertised
    }

    subscript(option: Option) -> Bool? { values[option] }

    func changing(_ option: Option, to enabled: Bool) throws -> Data {
        guard values[option] != nil, var document = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        // The plugin replaces the entire preferences object. Preserve every
        // other field in the fresh server document, including unknown fields.
        document[option.rawValue] = enabled
        return try JSONSerialization.data(withJSONObject: document)
    }
}

@MainActor
@Observable
final class AchievementFriendPrivacyState {
    private(set) var privacy: AchievementFriendPrivacy?
    private(set) var hasLoaded = false
    private(set) var isSaving = false
    private(set) var needsRefresh = false
    private var loadID: UUID?

    func load(client: AchievementsClient, configuration: AchievementConfiguration, whileCurrent: () -> Bool) async {
        guard configuration.showsFriends, whileCurrent(), !Task.isCancelled, !isSaving else { return }
        let id = UUID()
        loadID = id
        let latest = await client.friendPrivacy()
        guard loadID == id, whileCurrent(), !Task.isCancelled else { return }
        if let latest { privacy = latest }
        hasLoaded = true
        needsRefresh = latest == nil && privacy != nil
    }

    func set(_ option: AchievementFriendPrivacy.Option, to enabled: Bool, client: AchievementsClient,
             configuration: AchievementConfiguration, whileCurrent: () -> Bool) async {
        guard configuration.showsFriends, whileCurrent(), !Task.isCancelled, !isSaving, !needsRefresh,
              let current = privacy?[option], current != enabled else { return }
        isSaving = true
        loadID = nil
        defer { isSaving = false }

        let fresh = await client.friendPrivacy()
        guard whileCurrent(), !Task.isCancelled else { return }
        guard let fresh else {
            needsRefresh = true
            return
        }
        guard let currentValue = fresh[option], currentValue != enabled else {
            privacy = fresh
            return
        }
        guard let changed = try? fresh.changing(option, to: enabled) else {
            needsRefresh = true
            return
        }
        needsRefresh = true
        guard await client.saveFriendPrivacy(changed), whileCurrent(), !Task.isCancelled,
              let confirmed = await client.friendPrivacy(), whileCurrent(), !Task.isCancelled,
              confirmed[option] == enabled else { return }
        privacy = confirmed
        needsRefresh = false
    }
}

struct AchievementFriendPrivacyView: View {
    let client: AchievementsClient
    let configuration: AchievementConfiguration
    let profileScope: AchievementProfileScope
    let friends: AchievementFriendsState
    private var state: AchievementFriendPrivacyState { friends.privacy }
    @Environment(Accounts.self) private var accounts
    #if os(iOS)
    @Environment(\.foregroundAchievementMessages) private var foregroundMessages
    @AppStorage(AchievementForegroundMessages.muteStorageKey) private var muteDuringPlayback = true
    #endif

    var body: some View {
        Group {
            if !allowsProfile {
                ContentUnavailableView("Friends Privacy Unavailable", systemImage: "lock.shield")
            } else if let privacy = state.privacy {
                preferences(privacy)
            } else if state.hasLoaded {
                ContentUnavailableView {
                    Label("Friends Privacy Unavailable", systemImage: "lock.shield")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                    blockedUsersLink
                }
            } else {
                ProgressView("Loading Friends Privacy")
            }
        }
        .navigationTitle("Privacy")
        .task { await load() }
    }

    private var allowsProfile: Bool { configuration.showsFriends && profileScope.allows(in: accounts) }

    private var supportsIncomingAnnouncements: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private func preferences(_ privacy: AchievementFriendPrivacy) -> some View {
        List {
            Section {
                ForEach(AchievementFriendPrivacy.Option.allCases) { option in
                    if let value = privacy[option], option != .messageNotifications || supportsIncomingAnnouncements {
                        Toggle(isOn: binding(for: option, currentValue: value)) { option.label }
                            .disabled(friends.isUpdating || friends.needsBlockRefresh || state.needsRefresh)
                            .accessibilityIdentifier("achievements.friends.privacy.\(option.rawValue)")
                    }
                }
                #if os(iOS)
                if supportsIncomingAnnouncements, privacy[.messageNotifications] == true {
                    Toggle("Mute During Playback", isOn: Binding(get: { muteDuringPlayback }, set: { enabled in
                        guard allowsProfile else { return }
                        muteDuringPlayback = enabled
                    }))
                    .accessibilityIdentifier("achievements.friends.privacy.muteDuringPlayback")
                }
                #endif
            }
            Section { blockedUsersLink }
            if state.isSaving {
                ProgressView("Saving Friends Privacy")
            } else if friends.needsBlockRefresh {
                Text("Refresh blocked users before changing your Friends privacy settings.")
            } else if state.needsRefresh {
                Section {
                    Text("Moonfin couldn’t confirm your privacy settings. Refresh to check what Jellyfin saved.")
                    Button("Try Again") { Task { await load() } }
                }
            }
        }
        .refreshable { await load() }
    }

    private var blockedUsersLink: some View {
        NavigationLink {
            AchievementBlockedUsersView(client: client, configuration: configuration, profileScope: profileScope, friends: friends)
        } label: {
            Label("Blocked users", systemImage: "hand.raised.slash")
        }
        .accessibilityIdentifier("achievements.friends.blocked")
    }

    private func binding(for option: AchievementFriendPrivacy.Option, currentValue: Bool) -> Binding<Bool> {
        Binding {
            state.privacy?[option] ?? currentValue
        } set: { enabled in
            Task {
                await friends.changePrivacy(option, to: enabled, client: client, configuration: configuration,
                                            whileCurrent: { allowsProfile })
                #if os(iOS)
                if option == .messageNotifications, allowsProfile {
                    foregroundMessages?.refreshPreference(for: profileScope)
                }
                #endif
            }
        }
    }

    private func load() async {
        await state.load(client: client, configuration: configuration, whileCurrent: { allowsProfile })
    }
}

private extension AchievementFriendPrivacy.Option {
    @ViewBuilder
    var label: some View {
        switch self {
        case .appearOffline:
            VStack(alignment: .leading, spacing: 4) {
                Text("Appear Offline")
                Text("Friends always see you as offline").font(.subheadline).foregroundStyle(.secondary)
            }
        case .hideNowPlaying:
            VStack(alignment: .leading, spacing: 4) {
                Text("Hide What I'm Watching")
                Text("Friends still see you online, but not what's playing").font(.subheadline).foregroundStyle(.secondary)
            }
        case .hideLastWatched:
            VStack(alignment: .leading, spacing: 4) {
                Text("Hide My Last Watched")
                Text("Friends won't see what you watched last while you're offline").font(.subheadline).foregroundStyle(.secondary)
            }
        case .messageNotifications:
            VStack(alignment: .leading, spacing: 4) {
                Text("Message Notifications")
                Text("Show a banner when a friend messages you")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
