import SwiftUI

struct AchievementMessagesInbox: Sendable {
    let id: UUID
    let threads: [AchievementMessageThread]
    let names: [String: String]
    let blocked: AchievementBlockedUsers?
    let isComplete: Bool

    init(id: UUID = UUID(), threads: [AchievementMessageThread], names: [String: String], blocked: AchievementBlockedUsers?,
         isComplete: Bool = false) {
        self.id = id
        self.threads = threads
        self.names = names
        self.blocked = blocked
        self.isComplete = isComplete
    }

    @MainActor
    static func fetch(client: AchievementsClient, whileCurrent: () -> Bool) async -> Self? {
        guard whileCurrent(), !Task.isCancelled, let listed = await client.messageThreads(),
              whileCurrent(), !Task.isCancelled else { return nil }
        if listed.threads.isEmpty {
            return .init(threads: [], names: [:], blocked: nil, isComplete: listed.isComplete)
        }
        async let directoryRequest = client.friendDirectory()
        async let blockedRequest = client.blockedUsers()
        let (directory, blocked) = await (directoryRequest, blockedRequest)
        guard whileCurrent(), !Task.isCancelled else { return nil }
        return .init(threads: listed.threads, names: names(from: directory, excluding: client.server.session.userID),
                     blocked: blocked, isComplete: listed.isComplete && directory != nil && blocked != nil)
    }

    static func names(from directory: AchievementFriendDirectory?, excluding userID: String) -> [String: String] {
        let owner = AchievementFriendRequest.key(for: userID)
        return Dictionary(uniqueKeysWithValues: (directory?.people ?? []).filter { $0.id != owner }.map { ($0.id, $0.name) })
    }

    func stillContains(_ thread: AchievementMessageThread) -> Bool {
        threads.contains { $0.id == thread.id && $0.kind == thread.kind && $0.knowsParticipants
            && Set($0.participantIDs) == Set(thread.participantIDs) && $0.directPartnerID == thread.directPartnerID }
    }

    func name(for id: String) -> String? {
        guard blocked?.contains(id) == false else { return nil }
        return names[id]
    }

    func directName(of thread: AchievementMessageThread) -> String? { thread.directPartnerID.flatMap(name(for:)) }

    func canOpen(_ thread: AchievementMessageThread) -> Bool {
        if thread.kind == .dm { return directName(of: thread) != nil }
        return thread.knowsParticipants
    }

    func permits(_ announcement: AchievementIncomingMessage) -> Bool {
        isComplete && stillContains(announcement.thread) &&
            threads.contains { $0.id == announcement.thread.id && !$0.lastFromMe && $0.unreadCount > 0 &&
                $0.lastAt == announcement.thread.lastAt && showsPreview(for: $0) }
    }

    func showsPreview(for thread: AchievementMessageThread) -> Bool {
        if thread.kind == .dm { return directName(of: thread) != nil }
        return thread.lastFromMe || (thread.knowsParticipants && !thread.participantIDs.isEmpty
            && thread.participantIDs.allSatisfy { name(for: $0) != nil })
    }
}

struct AchievementIncomingMessage {
    let thread: AchievementMessageThread
    let title: String
    let preview: String
}

struct AchievementIncomingMessageTracker {
    private var seen: [String: AchievementMessageThread]?
    private var lastTimestamp: Date?

    mutating func reset() {
        seen = nil
        lastTimestamp = nil
    }

    mutating func observe(_ inbox: AchievementMessagesInbox, excluding openThreads: Set<String> = []) -> AchievementIncomingMessage? {
        guard inbox.isComplete, inbox.threads.isEmpty || inbox.blocked != nil else {
            reset()
            return nil
        }
        let previous = seen
        let cutoff = lastTimestamp
        seen = Dictionary(uniqueKeysWithValues: inbox.threads.map { ($0.id, $0) })
        if let highest = inbox.threads.compactMap(\.lastAt).max(), cutoff.map({ highest > $0 }) ?? true {
            lastTimestamp = highest
        }
        guard let previous else { return nil }
        let ordered = inbox.threads.sorted { ($0.lastAt ?? .distantPast) > ($1.lastAt ?? .distantPast) }
        for thread in ordered where !openThreads.contains(thread.id) && !thread.lastFromMe &&
            thread.unreadCount > 0 && inbox.showsPreview(for: thread) {
            let isNew: Bool
            if let before = previous[thread.id] {
                guard before.kind == thread.kind, before.directPartnerID == thread.directPartnerID,
                      before.knowsParticipants, thread.knowsParticipants,
                      Set(before.participantIDs) == Set(thread.participantIDs) else { continue }
                if let last = thread.lastAt, let old = before.lastAt, last < old { continue }
                isNew = thread.unreadCount > before.unreadCount || thread.lastAt.map { $0 > (before.lastAt ?? .distantPast) } == true
            } else {
                isNew = cutoff.map { boundary in thread.lastAt.map { $0 > boundary } == true } ?? true
            }
            guard isNew else { continue }
            let title = inbox.directName(of: thread) ?? thread.title ?? String(localized: "Messages")
            let preview: String
            if thread.hasAttachment && (thread.lastMessage.isEmpty || thread.lastMessage == "[image]") {
                preview = String(localized: "Photo")
            } else if thread.hasItem && (thread.lastMessage.isEmpty || thread.lastMessage == "[recommendation]") {
                preview = String(localized: "Recommendation")
            } else if !thread.lastMessage.isEmpty {
                preview = thread.lastMessage
            } else {
                continue
            }
            return AchievementIncomingMessage(thread: thread, title: title, preview: preview)
        }
        return nil
    }
}

@MainActor
@Observable
final class AchievementMessagesState {
    private(set) var inbox: AchievementMessagesInbox?
    private(set) var hasLoaded = false
    private var requestID: UUID?
    private var unlistedDirect: AchievementMessageThread?

    init(inbox: AchievementMessagesInbox? = nil) {
        self.inbox = inbox
        hasLoaded = inbox != nil
    }

    func load(client: AchievementsClient, configuration: AchievementConfiguration, whileCurrent: () -> Bool,
              readInbox: (() async -> AchievementMessagesInbox?)? = nil) async {
        guard configuration.showsFriends, whileCurrent(), !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
        unlistedDirect = nil
        let latest: AchievementMessagesInbox?
        if let readInbox {
            latest = await readInbox()
        } else {
            latest = await AchievementMessagesInbox.fetch(client: client, whileCurrent: {
                self.requestID == id && whileCurrent()
            })
        }
        guard requestID == id, whileCurrent(), !Task.isCancelled else { return }
        inbox = latest
        hasLoaded = true
    }

    func installGroupInbox(_ inbox: AchievementMessagesInbox) {
        requestID = nil
        self.inbox = inbox
        hasLoaded = true
    }

    func installDirectInbox(_ inbox: AchievementMessagesInbox, unlisted: AchievementMessageThread?) {
        requestID = nil
        self.inbox = inbox
        unlistedDirect = unlisted
        hasLoaded = true
    }

    func updateSummaries(from latest: AchievementMessageThreadList?, for inboxID: UUID, visibility: AchievementMessagesInbox,
                         verifiedEmptyThread: AchievementMessageThread? = nil) {
        guard let inbox, inbox.id == inboxID else { return }
        var threads = latest?.threads ?? inbox.threads
        if let thread = verifiedEmptyThread, inbox.stillContains(thread), visibility.canOpen(thread) {
            let empty = AchievementMessageThread(clearedHistoryOf: thread)
            if latest == nil, let index = threads.firstIndex(where: { $0.id == thread.id }) {
                threads[index] = empty
            } else if let partner = thread.directPartnerID, latest?.canLocateDirects == true,
                      !threads.contains(where: { $0.id == thread.id || $0.directPartnerID == partner }) {
                unlistedDirect = empty
            }
        }
        // Jellyfin omits empty DMs from the inbox. An independently verified
        // direct destination stays open until it has a message or the inbox reloads.
        if let latest, let unlistedDirect {
            if latest.canLocateDirects && !threads.contains(where: {
                $0.id == unlistedDirect.id || $0.directPartnerID == unlistedDirect.directPartnerID
            }) {
                threads.append(unlistedDirect)
            } else {
                self.unlistedDirect = nil
            }
        }
        self.inbox = AchievementMessagesInbox(id: inbox.id, threads: threads, names: visibility.names, blocked: visibility.blocked)
    }
}

@MainActor
@Observable
final class AchievementMessageDetailsState {
    private(set) var conversation: AchievementMessageConversation?
    private(set) var hasLoaded = false
    private var requestID: UUID?

    func adopt(_ conversation: AchievementMessageConversation, for thread: AchievementMessageThread, viewer: String) {
        guard conversation.matches(thread, viewer: viewer) else { return }
        self.conversation = conversation
    }

    func load(_ thread: AchievementMessageThread, viewer: String, whileCurrent: () -> Bool,
              fetch: () async -> AchievementMessageConversation?) async {
        guard whileCurrent(), !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
        conversation = nil
        hasLoaded = false
        let fresh = await fetch()
        guard requestID == id, whileCurrent(), !Task.isCancelled else { return }
        conversation = fresh.flatMap { $0.matches(thread, viewer: viewer) ? $0 : nil }
        hasLoaded = true
    }
}

struct AchievementMessagesView: View {
    let client: AchievementsClient
    let configuration: AchievementConfiguration
    let profileScope: AchievementProfileScope
    let delivery: AchievementMessageDeliveryState
    let groupCreation: AchievementGroupCreationState
    let groupInfo: AchievementGroupInfoState
    let blockState: AchievementFriendsState
    @Environment(Accounts.self) private var accounts
    @State private var state = AchievementMessagesState()
    @State private var opensNewGroup = false
    #if os(iOS)
    @Environment(\.foregroundAchievementMessages) private var foregroundMessages
    #endif

    var body: some View {
        Group {
            if !allowsProfile {
                ContentUnavailableView("Messages Unavailable", systemImage: "bubble.left.and.bubble.right")
            } else if let inbox = state.inbox {
                if inbox.threads.isEmpty {
                    ContentUnavailableView("No messages yet.", systemImage: "bubble.left.and.bubble.right")
                        .refreshable { await load() }
                } else {
                    List(inbox.threads) { thread in
                        if inbox.canOpen(thread) {
                            NavigationLink {
                                AchievementMessageDetailsView(client: client, profileScope: profileScope, configuration: configuration,
                                                              messages: state, inbox: inbox, thread: thread, delivery: delivery,
                                                              groupInfo: groupInfo, blockState: blockState)
                            } label: {
                                threadRow(thread, inbox: inbox)
                            }
                            .accessibilityIdentifier("achievements.messages.thread.\(thread.id)")
                        } else {
                            threadRow(thread, inbox: inbox)
                        }
                    }
                    .refreshable { await load() }
                }
            } else if state.hasLoaded {
                ContentUnavailableView {
                    Label("Messages Unavailable", systemImage: "bubble.left.and.bubble.right")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading Messages")
            }
        }
        .navigationTitle("Messages")
        .toolbar {
            if allowsProfile, state.inbox != nil {
                ToolbarItem {
                    Button("New Group", systemImage: "person.2.badge.plus") { opensNewGroup = true }
                        .accessibilityIdentifier("achievements.messages.newGroup")
                }
            }
        }
        .navigationDestination(isPresented: $opensNewGroup) {
            AchievementNewGroupView(client: client, configuration: configuration, profileScope: profileScope,
                                    creation: groupCreation, messages: state, delivery: delivery, groupInfo: groupInfo)
        }
        .task { if !state.hasLoaded { await load() } }
    }

    private var allowsProfile: Bool { configuration.showsFriends && profileScope.allows(in: accounts) }

    private func load() async {
        #if os(iOS)
        if let foregroundMessages, foregroundMessages.scope == profileScope {
            await state.load(client: client, configuration: configuration, whileCurrent: { allowsProfile }, readInbox: {
                await foregroundMessages.snapshot(for: profileScope) {
                    await AchievementMessagesInbox.fetch(client: client, whileCurrent: {
                        profileScope.allows(in: accounts) && foregroundMessages.scope == profileScope
                    })
                }
            })
            return
        }
        #endif
        await state.load(client: client, configuration: configuration, whileCurrent: { allowsProfile })
    }

    private func threadRow(_ thread: AchievementMessageThread, inbox: AchievementMessagesInbox) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    inbox.title(of: thread)
                        .fontWeight(thread.unreadCount > 0 ? .semibold : .regular)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: thread.kind == .group ? "person.2" : "person.crop.circle")
                }
                if inbox.showsPreview(for: thread), let preview = thread.preview {
                    preview.lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let date = thread.lastAt {
                Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
            }
            if thread.unreadCount > 0 {
                Text("\(thread.unreadCount)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .accessibilityLabel("\(thread.unreadCount) unread")
            }
        }
    }
}

struct AchievementMessageDetailsView: View {
    let client: AchievementsClient
    let profileScope: AchievementProfileScope
    let configuration: AchievementConfiguration
    let messages: AchievementMessagesState
    let inbox: AchievementMessagesInbox
    let thread: AchievementMessageThread
    let delivery: AchievementMessageDeliveryState
    var groupInfo: AchievementGroupInfoState? = nil
    var blockState: AchievementFriendsState? = nil
    @Environment(Accounts.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @State private var state = AchievementMessageDetailsState()
    @State private var confirmsHistory = false
    @State private var opensHistory = false
    @State private var adoptedThread: AchievementMessageThread?
    @State private var opensGroupInfo = false
    @State private var exitsDetails = false

    private var selectedThread: AchievementMessageThread { adoptedThread ?? thread }

    var body: some View {
        Group {
            if let currentInbox, state.conversation != nil {
                let latestThread = currentInbox.threads.first { $0.id == selectedThread.id } ?? selectedThread
                List {
                    Section {
                        LabeledContent("Unread", value: unreadCount.formatted())
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("achievements.messages.unread")
                        if let date = latestThread.lastAt {
                            LabeledContent("Last Message") { Text(date, style: .relative) }
                        }
                    }
                    Section {
                        Button("Open History and Mark as Read") { confirmsHistory = true }
                            .accessibilityIdentifier("achievements.messages.openHistory")
                    }
                    if selectedThread.kind == .group, groupInfo != nil {
                        Section {
                            Button("Group Info") { opensGroupInfo = true }
                                .accessibilityIdentifier("achievements.messages.groupInfo")
                        }
                    }
                    if currentInbox.showsPreview(for: latestThread), let preview = latestThread.preview {
                        Section("Latest Preview") { preview }
                    }
                    if !selectedThread.participantIDs.isEmpty {
                        Section("Participants") {
                            ForEach(selectedThread.participantIDs, id: \.self) { id in
                                if let name = currentInbox.name(for: id) {
                                    Text(name)
                                } else if currentInbox.blocked?.contains(id) == true {
                                    Text("Blocked account")
                                } else {
                                    Text("Unknown participant")
                                }
                            }
                        }
                    }
                }
            } else if !allowsThread {
                ContentUnavailableView("Thread Details Unavailable", systemImage: "bubble.left.and.bubble.right")
            } else if state.hasLoaded {
                ContentUnavailableView {
                    Label("Thread Details Unavailable", systemImage: "bubble.left.and.bubble.right")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading Thread Details")
            }
        }
        .navigationTitle(title)
        #if os(iOS)
        .modifier(AchievementOpenThreadScope(threadID: selectedThread.id, profile: profileScope))
        #endif
        .task { await load() }
        .onAppear {
            if exitsDetails {
                exitsDetails = false
                dismiss()
            }
        }
        .alert("Open history and mark as read?", isPresented: $confirmsHistory) {
            Button("Open History") { if allowsThread, state.conversation != nil { opensHistory = true } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Jellyfin marks unread messages in this conversation as read when you open the history.")
        }
        .navigationDestination(isPresented: $opensGroupInfo) {
            if let groupInfo {
                AchievementGroupInfoView(client: client, configuration: configuration, profileScope: profileScope,
                                         thread: selectedThread, inboxID: inbox.id, messages: messages, groupInfo: groupInfo) { verified, updatedThread in
                    if let updatedThread { adoptedThread = updatedThread }
                    state.adopt(verified, for: updatedThread ?? selectedThread, viewer: profileScope.session.userID)
                } closeGroup: {
                    exitsDetails = true
                    opensGroupInfo = false
                }
            }
        }
        .navigationDestination(isPresented: $opensHistory) {
            AchievementConversationHistoryView(thread: selectedThread, inboxID: inbox.id, client: client,
                                               configuration: configuration, profileScope: profileScope, messages: messages,
                                               delivery: delivery, blockState: blockState) {
                exitsDetails = true
                opensHistory = false
            }
        }
    }

    private var title: Text {
        guard let currentInbox else { return Text("Messages") }
        if selectedThread.kind == .group, let conversation = state.conversation {
            if let title = conversation.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return Text(title)
            }
            return Text("Group chat")
        }
        return currentInbox.title(of: selectedThread)
    }

    private func load() async {
        await state.load(selectedThread, viewer: profileScope.session.userID, whileCurrent: { allowsThread }) {
            await client.messageConversation(selectedThread.id)
        }
    }

    private var unreadCount: Int {
        messages.inbox?.threads.first { $0.id == selectedThread.id }?.unreadCount ?? selectedThread.unreadCount
    }

    private var allowsThread: Bool { currentInbox != nil }

    private var currentInbox: AchievementMessagesInbox? {
        guard configuration.showsFriends, profileScope.allows(in: accounts), let latest = messages.inbox,
              latest.id == inbox.id, latest.stillContains(selectedThread), latest.canOpen(selectedThread) else { return nil }
        return latest
    }
}

private extension AchievementMessagesInbox {
    func title(of thread: AchievementMessageThread) -> Text {
        if thread.kind == .group { return thread.title.map { Text($0) } ?? Text("Group chat") }
        if let name = directName(of: thread) { return Text(name) }
        if let partner = thread.directPartnerID, blocked?.contains(partner) == true { return Text("Blocked account") }
        return Text("Unknown participant")
    }
}

private extension AchievementMessageThread {
    var preview: Text? {
        let content: Text
        if hasAttachment && (lastMessage.isEmpty || lastMessage == "[image]") {
            content = Text("Photo")
        } else if hasItem && (lastMessage.isEmpty || lastMessage == "[recommendation]") {
            content = Text("Recommendation")
        } else if !lastMessage.isEmpty {
            content = Text(lastMessage)
        } else {
            return nil
        }
        return lastFromMe ? Text("You: \(content)") : content
    }
}

#if os(iOS)
extension EnvironmentValues {
    @Entry var foregroundAchievementMessages: AchievementForegroundMessages? = nil
}

@MainActor
@Observable
final class AchievementForegroundMessages {
    static let muteStorageKey = "muteFriendMessagesDuringPlayback"

    enum Surface: Equatable {
        case browsing
        case movie(UUID)
        case covered
    }

    struct Banner: Identifiable {
        let id = UUID()
        let message: AchievementIncomingMessage
        let surface: Surface
    }

    private(set) var scope: AchievementProfileScope?
    private(set) var banner: Banner?
    private(set) var preferenceRevision = UUID()
    @ObservationIgnored private var transfer: (id: UUID, task: Task<AchievementMessagesInbox?, Never>)?
    @ObservationIgnored private var recent: (time: ContinuousClock.Instant, inbox: AchievementMessagesInbox)?
    @ObservationIgnored private var tracker = AchievementIncomingMessageTracker()
    @ObservationIgnored private(set) var generation = UUID()
    @ObservationIgnored private var surface = Surface.browsing
    @ObservationIgnored private var openThreads: [UUID: String] = [:]

    func activate(_ next: AchievementProfileScope?) {
        if scope != next {
            surface = .browsing
            openThreads.removeAll()
        }
        scope = next
        generation = UUID()
        transfer?.task.cancel()
        transfer = nil
        recent = nil
        tracker.reset()
        banner = nil
    }

    func snapshot(for scope: AchievementProfileScope, reusesRecent: Bool = false,
                  read: @escaping @MainActor () async -> AchievementMessagesInbox?) async -> AchievementMessagesInbox? {
        guard self.scope == scope, !Task.isCancelled else { return nil }
        let generation = self.generation
        if let transfer {
            let result = await transfer.task.value
            return self.scope == scope && self.generation == generation && !Task.isCancelled ? result : nil
        }
        if reusesRecent, let recent, recent.time.duration(to: .now) < .seconds(1) { return recent.inbox }
        let id = UUID()
        let task = Task { await read() }
        transfer = (id, task)
        let result = await task.value
        guard self.scope == scope, self.generation == generation, transfer?.id == id else { return nil }
        transfer = nil
        if let result {
            recent = (.now, result)
        } else {
            recent = nil
        }
        return Task.isCancelled ? nil : result
    }

    func observe(_ inbox: AchievementMessagesInbox, scope: AchievementProfileScope, muteDuringPlayback: Bool) {
        guard self.scope == scope else { return }
        if let banner, !inbox.permits(banner.message) { self.banner = nil }
        let arrival = tracker.observe(inbox, excluding: Set(openThreads.values))
        guard let arrival, surface != .covered else { return }
        if case .movie = surface, muteDuringPlayback { return }
        banner = Banner(message: arrival, surface: surface)
    }

    func loseSummaryAuthority(for scope: AchievementProfileScope) {
        guard self.scope == scope else { return }
        tracker.reset()
        banner = nil
    }

    func refreshPreference(for scope: AchievementProfileScope) {
        guard self.scope == scope else { return }
        loseSummaryAuthority(for: scope)
        preferenceRevision = UUID()
    }

    func setSurface(_ next: Surface, scope: AchievementProfileScope) {
        guard self.scope == scope, surface != next else { return }
        surface = next
        banner = nil
    }

    func openThread(_ id: String, visit: UUID, scope: AchievementProfileScope) {
        guard self.scope == scope else { return }
        openThreads[visit] = id
        if banner?.message.thread.id == id { banner = nil }
    }

    func closeThread(visit: UUID) {
        openThreads[visit] = nil
    }

    func allowsBannerOpening(_ id: String, for scope: AchievementProfileScope,
                             generation: UUID, revision: UUID) -> Bool {
        self.scope == scope && self.generation == generation && preferenceRevision == revision &&
            surface == .browsing && !openThreads.values.contains(id)
    }

    func dismiss(_ id: UUID) {
        if banner?.id == id { banner = nil }
    }
}

struct AchievementForegroundMessagesHost: ViewModifier {
    private struct Check: Equatable {
        let scope: AchievementProfileScope?
        let preferenceRevision: UUID
    }

    let accounts: Accounts
    let demo: Bool
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AchievementForegroundMessages.muteStorageKey) private var muteDuringPlayback = true
    @State private var messages = AchievementForegroundMessages()

    private var scope: AchievementProfileScope? {
        guard !demo, UIDevice.current.userInterfaceIdiom == .phone, scenePhase == .active,
              let active = accounts.active, active.kind == .jellyfin, !active.token.isEmpty, !active.userID.isEmpty
        else { return nil }
        let scope = AchievementProfileScope(session: active, revision: accounts.activeProfileRevision)
        return scope.allows(in: accounts) ? scope : nil
    }

    func body(content: Content) -> some View {
        content
            .environment(\.foregroundAchievementMessages, UIDevice.current.userInterfaceIdiom == .phone ? messages : nil)
            .task(id: Check(scope: scope, preferenceRevision: messages.preferenceRevision)) {
                let current = scope
                let revision = messages.preferenceRevision
                messages.activate(current)
                guard let current else { return }
                await observe(for: current, revision: revision)
            }
            .task(id: messages.banner?.id) {
                guard let id = messages.banner?.id else { return }
                do {
                    try await Task.sleep(for: .seconds(8))
                    messages.dismiss(id)
                } catch {}
            }
    }

    private func observe(for current: AchievementProfileScope, revision: UUID) async {
        func isCurrent() -> Bool {
            scope == current && messages.scope == current && messages.preferenceRevision == revision && !Task.isCancelled
        }
        let client = AchievementsClient(server: MediaServer(session: current.session))
        guard isCurrent(), await client.configuration()?.showsFriends == true, isCurrent() else { return }
        while isCurrent() {
            guard await client.friendPrivacy()?[.messageNotifications] == true, isCurrent() else {
                if isCurrent() { messages.loseSummaryAuthority(for: current) }
                return
            }
            let inbox = await messages.snapshot(for: current, reusesRecent: true) {
                await AchievementMessagesInbox.fetch(client: client, whileCurrent: {
                    current.allows(in: accounts) && scope == current &&
                        messages.scope == current && messages.preferenceRevision == revision
                })
            }
            guard isCurrent() else { return }
            if let inbox {
                messages.observe(inbox, scope: current, muteDuringPlayback: muteDuringPlayback)
            } else {
                messages.loseSummaryAuthority(for: current)
            }
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                return
            }
        }
    }
}

struct AchievementOpenThreadScope: ViewModifier {
    let threadID: String
    let profile: AchievementProfileScope
    @Environment(\.foregroundAchievementMessages) private var messages
    @Environment(Accounts.self) private var accounts
    @State private var visit = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { register() }
            .onChange(of: messages?.scope) { _, _ in register() }
            .onChange(of: threadID) { _, _ in register() }
            .onDisappear { messages?.closeThread(visit: visit) }
    }

    private func register() {
        guard profile.allows(in: accounts) else { return }
        messages?.openThread(threadID, visit: visit, scope: profile)
    }
}

struct AchievementForegroundBannerLayer: View {
    let surface: AchievementForegroundMessages.Surface
    @Environment(\.foregroundAchievementMessages) private var messages
    @Environment(Accounts.self) private var accounts
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AchievementForegroundMessages.muteStorageKey) private var muteDuringPlayback = true
    @State private var request: OpenRequest?
    @State private var conversation: OpenConversation?

    private struct OpenRequest: Identifiable {
        let id: UUID
        let announcement: AchievementIncomingMessage
        let profile: AchievementProfileScope
        let generation: UUID
        let preferenceRevision: UUID
    }

    private struct OpenConversation: Identifiable {
        let id: UUID
        let client: AchievementsClient
        let configuration: AchievementConfiguration
        let profile: AchievementProfileScope
        let thread: AchievementMessageThread
        let inbox: AchievementMessagesInbox
    }

    var body: some View {
        if surface == .browsing {
            VStack(spacing: 0) { bannerContent }
                .task(id: request?.id) {
                    if let request { await openConversation(for: request) }
                }
                .sheet(item: $conversation) { destination in
                    BannerConversationView(destination: destination)
                }
        } else {
            bannerContent
        }
    }

    @ViewBuilder
    private var bannerContent: some View {
        if let messages, let banner = messages.banner, banner.surface == surface,
           messages.scope?.allows(in: accounts) == true, scenePhase == .active,
           surface == .browsing || !muteDuringPlayback {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "bubble.left.fill").foregroundStyle(.tint).accessibilityHidden(true)
                if surface == .browsing {
                    Button {
                        requestOpen(banner, messages: messages)
                    } label: {
                        messageText(banner.message)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(request != nil || conversation != nil)
                    .accessibilityIdentifier("achievements.messages.incoming.open")
                } else {
                    messageText(banner.message)
                    Spacer()
                }
                Button {
                    messages.dismiss(banner.id)
                } label: {
                    Label("Dismiss", systemImage: "xmark").labelStyle(.iconOnly)
                }
                .accessibilityIdentifier("achievements.messages.incoming.dismiss")
            }
            .padding(12)
            .background(.regularMaterial, in: .rect(cornerRadius: 16))
            .padding(.horizontal)
            .padding(.vertical, 4)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("achievements.messages.incoming")
        }
    }

    private func messageText(_ message: AchievementIncomingMessage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message.title).font(.headline)
            Text(message.preview).font(.subheadline).lineLimit(2)
        }
    }

    private func requestOpen(_ banner: AchievementForegroundMessages.Banner, messages: AchievementForegroundMessages) {
        guard surface == .browsing, scenePhase == .active, request == nil, conversation == nil,
              messages.banner?.id == banner.id, let profile = messages.scope, profile.allows(in: accounts)
        else { return }
        request = OpenRequest(id: banner.id, announcement: banner.message, profile: profile,
                              generation: messages.generation, preferenceRevision: messages.preferenceRevision)
        messages.dismiss(banner.id)
    }

    private func openConversation(for selection: OpenRequest) async {
        defer {
            if request?.id == selection.id { request = nil }
        }
        guard let messages else { return }
        func isCurrent() -> Bool {
            request?.id == selection.id && scenePhase == .active && selection.profile.allows(in: accounts) &&
                messages.allowsBannerOpening(selection.announcement.thread.id, for: selection.profile,
                                             generation: selection.generation, revision: selection.preferenceRevision) &&
                !Task.isCancelled
        }
        let client = AchievementsClient(server: MediaServer(session: selection.profile.session))
        guard isCurrent(), let configuration = await client.configuration(), configuration.showsFriends, isCurrent(),
              await client.friendPrivacy()?[.messageNotifications] == true, isCurrent(),
              let inbox = await messages.snapshot(for: selection.profile, read: {
                  await AchievementMessagesInbox.fetch(client: client, whileCurrent: isCurrent)
              }), isCurrent(), inbox.permits(selection.announcement),
              let thread = inbox.threads.first(where: { $0.id == selection.announcement.thread.id }),
              await client.friendPrivacy()?[.messageNotifications] == true, isCurrent()
        else { return }

        conversation = OpenConversation(id: selection.id, client: client, configuration: configuration,
                                        profile: selection.profile, thread: thread, inbox: inbox)
    }

    private struct BannerConversationView: View {
        let destination: OpenConversation
        @Environment(\.dismiss) private var dismiss
        @State private var messages: AchievementMessagesState
        @State private var delivery = AchievementMessageDeliveryState()
        @State private var groupInfo = AchievementGroupInfoState()
        @State private var blockState = AchievementFriendsState()

        init(destination: OpenConversation) {
            self.destination = destination
            _messages = State(initialValue: AchievementMessagesState(inbox: destination.inbox))
        }

        var body: some View {
            NavigationStack {
                AchievementMessageDetailsView(client: destination.client, profileScope: destination.profile,
                                              configuration: destination.configuration, messages: messages,
                                              inbox: destination.inbox, thread: destination.thread, delivery: delivery,
                                              groupInfo: groupInfo, blockState: blockState)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                            .accessibilityIdentifier("achievements.messages.bannerClose")
                    }
                }
            }
        }
    }
}
#endif
