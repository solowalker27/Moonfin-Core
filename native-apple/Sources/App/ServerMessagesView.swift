import SwiftUI

struct ServerMessagesContext {
    let inbox: ServerMessageInbox
    let open: () -> Void
}

extension EnvironmentValues {
    @Entry var serverMessages: ServerMessagesContext? = nil
}

struct ServerMessagesHomeButton: View {
    @AppStorage(ServerMessageInbox.showHomeButtonKey) private var showButton = false
    @Environment(\.serverMessages) private var context

    var body: some View {
        if showButton, let context, !context.inbox.messages.isEmpty {
            Button(action: context.open) {
                Label("Server Messages", systemImage: context.inbox.unreadCount > 0 ? "envelope.badge" : "envelope")
            }
            .accessibilityValue(Text(context.inbox.unreadCount.formatted(.number)))
            .accessibilityIdentifier("serverMessages.home")
        }
    }
}

struct ServerMessagesHost: ViewModifier {
    private struct Source: Equatable {
        let session: ServerSession
        let endpoint: PlexMoonbaseEndpoint?
    }

    private struct Refresh: Equatable {
        let source: Source?
        let active: Bool
    }

    private struct Relay: Equatable {
        let scope: Refresh
        let remoteControl: Bool
        let wifiOnly: Bool
    }

    struct EmbyFollowEvents {
        let active: Bool
        let wifiOnly: Bool
        let receive: (Data, ServerSession) -> Void

        static let off = Self(active: false, wifiOnly: false, receive: { _, _ in })
    }

    private struct NotificationProbe: Equatable {
        let scope: Refresh
        let revision: UUID?
    }

    private struct Presentation: Identifiable {
        let id = UUID()
        let popups: [ServerMessage]?
    }

    private struct NotificationDelivery {
        let event: SeerrNotificationEvent
        let source: Source
        let seerrUserID: Int
        let authorizationID: UUID?

        var id: UUID { event.id }
    }

    private struct NotificationPresentation: Identifiable {
        let id = UUID()
        let access: SeerrNotificationAccess
        let route: SeerrNotificationRoute
    }

    let session: ServerSession?
    let companion: PlexMoonbaseEndpoint?
    let allowed: Bool
    let playerPresented: Bool
    let embyRemoteControl: Bool
    let onRemoteControl: (RemoteReceiverEvent) async -> Void
    let onOpenLibraryItem: (MediaItem, SeerrNotificationAccess) -> Void
    var embyFollowEvents = EmbyFollowEvents.off

    @Environment(\.scenePhase) private var scenePhase
    @State private var loadedSource: Source?
    @State private var inbox: ServerMessageInbox?
    @State private var checkedInboxSource: Source?
    @State private var presentation: Presentation?
    @State private var notificationAccess: SeerrNotificationAccess?
    @State private var notificationAccessVerified = false
    @State private var notificationRevision: UUID?
    @State private var notification: NotificationDelivery?
    @State private var notificationPresentation: NotificationPresentation?
    @State private var notificationItemLookup: NotificationPresentation?
    @State private var notificationItemUnavailable = false

    private var source: Source? {
        guard allowed, let session, session.kind != .plex || companion != nil else { return nil }
        return Source(session: session, endpoint: companion)
    }

    private var canPresent: Bool { source != nil && scenePhase == .active && !playerPresented }

    private var notificationSource: Source? {
        #if os(iOS)
        guard let source, !SeerrAccountState.shared.blocks(
            SeerrAccountScope(session: source.session, companion: source.endpoint)
        ) else { return nil }
        return source
        #else
        return nil
        #endif
    }

    private var notificationSettingsAccess: SeerrNotificationAccess? {
        guard let notificationAccess,
              notificationAccess.client.server.session == notificationSource?.session,
              notificationAccess.client.companion == notificationSource?.endpoint,
              SeerrAccountState.shared.authorizationID(for: notificationAccess.client.accountScope)
                == notificationAccess.authorizationID else { return nil }
        return notificationAccess
    }

    private var currentNotificationAccess: SeerrNotificationAccess? {
        guard scenePhase == .active, notificationAccessVerified else { return nil }
        return notificationSettingsAccess
    }

    private var listensForInbox: Bool {
        checkedInboxSource == source && source != nil && inbox?.isUnsupported == false
    }

    private var relay: Relay {
        let inboxUsesRelay = source?.session.kind != .plex && listensForInbox
        let shared = inboxUsesRelay || currentNotificationAccess != nil || embyRemoteControl
        let follows = source?.session.kind == .emby && embyFollowEvents.active
        let active = scenePhase == .active && (shared || follows)
        return Relay(scope: Refresh(source: source, active: active), remoteControl: embyRemoteControl,
                     wifiOnly: follows && !shared && embyFollowEvents.wifiOnly)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.seerrNotificationAccess, notificationSettingsAccess)
            .environment(\.refreshSeerrNotificationAccess, { notificationRevision = UUID() })
            .environment(\.serverMessages, source == loadedSource ? inbox.map { inbox in
                ServerMessagesContext(inbox: inbox) {
                    if canPresent, presentation == nil { presentation = Presentation(popups: nil) }
                }
            } : nil)
            .task(id: Refresh(source: source, active: scenePhase == .active)) {
                if loadedSource != source {
                    presentation = nil
                    checkedInboxSource = nil
                    loadedSource = source
                    inbox = source.map { source in
                        let client = ServerMessagesClient(
                            server: MediaServer(session: source.session),
                            companion: source.endpoint.map { PlexMoonbaseCompanion(endpoint: $0) }
                        )
                        return ServerMessageInbox(scope: source.session.accountID, fetch: client.fetch)
                    }
                }
                guard scenePhase == .active, let inbox else { return }
                repeat {
                    await inbox.refresh()
                    guard !Task.isCancelled else { return }
                    checkedInboxSource = inbox.isUnsupported ? nil : source
                    guard !inbox.isUnsupported else { return }
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                } while !Task.isCancelled
            }
            .task(id: NotificationProbe(scope: Refresh(source: notificationSource, active: scenePhase == .active),
                                        revision: notificationRevision)) {
                notificationAccessVerified = false
                guard scenePhase == .active, let notificationSource else { return }
                let client = SeerrNotificationClient(server: MediaServer(session: notificationSource.session),
                                                     companion: notificationSource.endpoint)
                let access = await client.access()
                guard !Task.isCancelled, self.notificationSource == notificationSource else { return }
                notificationAccess = access
                notificationAccessVerified = true
                #if os(iOS)
                SeerrSystemNotifications.shared.updateActionAccess(access, for: notificationSource.session)
                openPendingSystemNotification()
                #endif
            }
            .task(id: relay) { await listen(for: relay) }
            .onChange(of: notificationSource) { previous, _ in
                notificationAccess = nil
                notificationAccessVerified = false
                clearNotifications()
                #if os(iOS)
                SeerrSystemNotifications.shared.clearActionAccess(for: previous?.session, companion: previous?.endpoint)
                openPendingSystemNotification()
                #endif
            }
            #if os(iOS)
            .onDisappear { SeerrSystemNotifications.shared.clearActionAccess(for: session, companion: companion) }
            #endif
            .onChange(of: inbox?.pendingPopups.map(\.id) ?? [], initial: true) { showPending() }
            .onChange(of: canPresent) {
                if canPresent {
                    showPending()
                    #if os(iOS)
                    openPendingSystemNotification()
                    #endif
                } else {
                    clearNotifications()
                    if !allowed { presentation = nil }
                }
            }
            .onChange(of: scenePhase) {
                if scenePhase != .active { notificationAccessVerified = false }
            }
            #if os(iOS)
            .onChange(of: SeerrSystemNotifications.shared.pending?.id, initial: true) {
                openPendingSystemNotification()
            }
            #endif
            .overlay(alignment: .top) {
                if let notification, canPresent, notification.source == notificationSource,
                   notification.seerrUserID == currentNotificationAccess?.user.id,
                   notification.authorizationID == currentNotificationAccess?.authorizationID {
                    SeerrNotificationBanner(event: notification.event,
                                            opensDestination: notification.event.route.map(canOpenNotification) == true) {
                        if self.notification?.id == notification.id { self.notification = nil }
                    } open: { route in
                        guard self.notification?.id == notification.id, notification.source == notificationSource,
                              notification.seerrUserID == currentNotificationAccess?.user.id,
                              notification.authorizationID == currentNotificationAccess?.authorizationID else { return }
                        openNotification(route)
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                }
            }
            .task(id: notification?.id) {
                guard let id = notification?.id else { return }
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                if !Task.isCancelled, notification?.id == id { notification = nil }
            }
            .task(id: notificationItemLookup?.id) { await resolveNotificationLibraryItem() }
            .alert("Title Unavailable", isPresented: $notificationItemUnavailable) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("This title isn’t available to the active profile.")
            }
            .sheet(item: $notificationPresentation) { selection in
                if matchesNotificationAccess(selection.access) {
                    SeerrNotificationDestination(route: selection.route, access: selection.access) {
                        canPresent && notificationPresentation?.id == selection.id && matchesNotificationAccess(selection.access)
                    }
                }
            }
            .sheet(item: $presentation, onDismiss: showPending) { presented in
                if let inbox {
                    if let popups = presented.popups {
                        ServerMessagesList(inbox: inbox, popups: popups)
                            .onAppear { inbox.markRead(popups.map(\.id)) }
                    } else {
                        ServerMessagesList(inbox: inbox)
                    }
                }
            }
    }

    private func listen(for relay: Relay) async {
        guard relay.scope.active, let source = relay.scope.source else { return }
        let server = MediaServer(session: source.session)
        switch source.session.kind {
        case .jellyfin, .plex:
            await MoonbaseMessageEvents.listen(server: server, companion: source.endpoint) { event in
                await receive(event, from: source)
            }
        case .emby:
            let client = RemoteReceiverClient(server: server)
            await client.listenSession(registeringRemoteControl: relay.remoteControl, wifiOnly: relay.wifiOnly) { frame in
                guard !Task.isCancelled, self.source == source, scenePhase == .active else { return }
                embyFollowEvents.receive(frame, source.session)
                if let event = MoonbaseMessageEvents.embyEvent(frame) {
                    await receive(event, from: source)
                } else if relay.remoteControl, let event = RemoteReceiverEvent.decode(frame) {
                    await onRemoteControl(event)
                }
            }
        }
    }

    private func receive(_ event: MoonbaseMessageEvents.Event, from source: Source) async {
        guard !Task.isCancelled, self.source == source, scenePhase == .active else { return }
        switch event {
        case .inboxChanged:
            if listensForInbox { await inbox?.refresh() }
        case .seerr(let event):
            guard let access = currentNotificationAccess else { return }
            if canPresent {
                notification = NotificationDelivery(event: event, source: source, seerrUserID: access.user.id,
                                                    authorizationID: access.authorizationID)
            }
            #if os(iOS)
            await SeerrSystemNotifications.shared.deliver(event, scope: access.systemNotificationScope,
                                                        allowRequestActions: access.user.canManageRequests)
            #endif
        }
    }

    private func clearNotifications() {
        notification = nil
        notificationPresentation = nil
        notificationItemLookup = nil
        notificationItemUnavailable = false
    }

    private func matchesNotificationAccess(_ access: SeerrNotificationAccess) -> Bool {
        currentNotificationAccess?.client.server.session == access.client.server.session
            && currentNotificationAccess?.client.companion == access.client.companion
            && currentNotificationAccess?.user.id == access.user.id
            && currentNotificationAccess?.authorizationID == access.authorizationID
    }

    private func canOpenNotification(_ route: SeerrNotificationRoute) -> Bool {
        guard route == .issues else { return true }
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .phone && notificationSource?.session.kind == .jellyfin
            && currentNotificationAccess?.user.canAccessIssues == true
        #else
        return false
        #endif
    }

    private func openNotification(_ route: SeerrNotificationRoute) {
        guard canPresent, let access = currentNotificationAccess, canOpenNotification(route) else { return }
        notification = nil
        let selection = NotificationPresentation(access: access, route: route)
        if case .item = route {
            notificationItemLookup = selection
        } else {
            notificationItemLookup = nil
            notificationPresentation = selection
        }
    }

    private func resolveNotificationLibraryItem() async {
        guard let requested = notificationItemLookup else { return }
        func isCurrent() -> Bool {
            !Task.isCancelled && canPresent && notificationItemLookup?.id == requested.id
                && currentNotificationAccess?.client.server.session == requested.access.client.server.session
                && currentNotificationAccess?.client.companion == requested.access.client.companion
                && currentNotificationAccess?.user.id == requested.access.user.id
                && currentNotificationAccess?.authorizationID == requested.access.authorizationID
        }
        guard isCurrent() else { return }
        do {
            let item = try await requested.access.libraryItem(for: requested.route)
            guard isCurrent() else { return }
            notificationItemLookup = nil
            onOpenLibraryItem(item, requested.access)
        } catch where isCurrent() {
            notificationItemLookup = nil
            notificationItemUnavailable = true
        } catch {}
    }

    #if os(iOS)
    private func openPendingSystemNotification() {
        let system = SeerrSystemNotifications.shared
        guard scenePhase == .active, let pending = system.pending else { return }
        guard let notificationSource, notificationSource.session.accountID == pending.scope.accountID,
              notificationSource.endpoint?.baseURL == pending.scope.companionURL else {
            _ = system.takePending()
            return
        }
        guard canPresent, notificationAccessVerified else { return }
        _ = system.takePending()
        guard let access = currentNotificationAccess,
              let route = pending.route(authorizedFor: access.systemNotificationScope) else { return }
        openNotification(route)
    }
    #endif

    private func showPending() {
        guard canPresent, loadedSource == source, presentation == nil, let inbox, !inbox.pendingPopups.isEmpty else { return }
        presentation = Presentation(popups: inbox.pendingPopups)
    }
}

private struct ServerMessagesList: View {
    let inbox: ServerMessageInbox
    var popups: [ServerMessage]? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let popups {
                    ForEach(popups) { message in ServerMessageBody(message: message) }
                } else if inbox.messages.isEmpty {
                    ContentUnavailableView("No Server Messages", systemImage: "envelope")
                } else {
                    ForEach(inbox.messages) { message in
                        NavigationLink {
                            ScrollView {
                                ServerMessageBody(message: message).frame(maxWidth: .infinity, alignment: .leading).padding()
                            }
                            .navigationTitle(message.title.isEmpty ? "Message" : message.title)
                            .onAppear { inbox.markRead([message.id]) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: inbox.isRead(message.id) ? "envelope.open" : "envelope.badge")
                                    .foregroundStyle(message.color.tint)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading) {
                                    Text(message.title.isEmpty ? "Message" : message.title)
                                    if let date = message.createdAt {
                                        Text(date, format: .dateTime.month().day()).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .accessibilityValue(inbox.isRead(message.id) ? "Read" : "Unread")
                        .accessibilityIdentifier("serverMessages.message.\(message.id)")
                    }
                }
            }
            .navigationTitle("Server Messages")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                if popups == nil {
                    ToolbarItem {
                        Menu("Message Actions", systemImage: "ellipsis.circle") {
                            Button("Mark All Read", systemImage: "envelope.open") { inbox.markRead(inbox.messages.map(\.id)) }
                                .disabled(inbox.unreadCount == 0)
                            Button("Refresh", systemImage: "arrow.clockwise") { Task { await inbox.refresh() } }
                                .disabled(inbox.isRefreshing)
                        }
                    }
                }
            }
        }
    }
}

private struct ServerMessageBody: View {
    let message: ServerMessage
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !message.title.isEmpty {
                Label(message.title, systemImage: "envelope")
                    .foregroundStyle(message.color.tint)
                    .font(.headline)
            }
            if !message.body.isEmpty {
                Text((try? AttributedString(markdown: message.body, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                     ?? AttributedString(message.body))
                    .textSelectionIfAvailable()
            }
            if let label = message.actionLabel, let url = message.actionURL {
                Link(label, destination: url)
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let safe = ServerMessage.webURL(url.absoluteString) else { return .discarded }
            openURL(safe)
            return .handled
        })
    }
}

private extension ServerMessage.Color {
    var tint: SwiftUI.Color {
        switch self {
        case .green: .green
        case .red: .red
        case .yellow: .orange
        case .blue: .blue
        case .white: .primary
        }
    }
}

private extension View {
    @ViewBuilder func textSelectionIfAvailable() -> some View {
        #if os(iOS)
        textSelection(.enabled)
        #else
        self
        #endif
    }
}
