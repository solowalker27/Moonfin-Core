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

    private struct Presentation: Identifiable {
        let id = UUID()
        let popups: [ServerMessage]?
    }

    let session: ServerSession?
    let companion: PlexMoonbaseEndpoint?
    let allowed: Bool
    let playerPresented: Bool

    @Environment(\.scenePhase) private var scenePhase
    @State private var loadedSource: Source?
    @State private var inbox: ServerMessageInbox?
    @State private var presentation: Presentation?

    private var source: Source? {
        guard allowed, let session, session.kind != .plex || companion != nil else { return nil }
        return Source(session: session, endpoint: companion)
    }

    private var canPresent: Bool { source != nil && scenePhase == .active && !playerPresented }

    func body(content: Content) -> some View {
        content
            .environment(\.serverMessages, source == loadedSource ? inbox.map { inbox in
                ServerMessagesContext(inbox: inbox) {
                    if canPresent, presentation == nil { presentation = Presentation(popups: nil) }
                }
            } : nil)
            .task(id: Refresh(source: source, active: scenePhase == .active)) {
                if loadedSource != source {
                    presentation = nil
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
                    guard !inbox.isUnsupported, !Task.isCancelled else { return }
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                } while !Task.isCancelled
            }
            .task(id: Refresh(source: source, active: scenePhase == .active && inbox?.isUnsupported == false)) {
                guard scenePhase == .active, let inbox, !inbox.isUnsupported, let source,
                      source == loadedSource, source.session.kind == .jellyfin else { return }
                await MoonbaseMessageEvents.listen(server: MediaServer(session: source.session)) { await inbox.refresh() }
            }
            .onChange(of: inbox?.pendingPopups.map(\.id) ?? [], initial: true) { showPending() }
            .onChange(of: canPresent) {
                if canPresent { showPending() }
                else if !allowed { presentation = nil }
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
