import SwiftUI

struct MoonbaseWatchPartyConversationButton: View {
    let coordinator: MoonbaseWatchPartyCoordinator
    @State private var showing = false

    var body: some View {
        if coordinator.room?.chatEnabled == true || coordinator.room?.reactionsEnabled == true {
            Button("Party Chat", systemImage: "bubble.left.and.bubble.right") { showing = true }
                .accessibilityIdentifier("watchParty.conversation")
                .sheet(isPresented: $showing) {
                    NavigationStack {
                        MoonbaseWatchPartyConversationView(coordinator: coordinator)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Done") { showing = false }
                                }
                            }
                    }
                }
        }
    }
}

struct MoonbaseWatchPartyReactionBanner: View {
    let coordinator: MoonbaseWatchPartyCoordinator
    @State private var visible: MoonbaseWatchPartyReaction?

    var body: some View {
        ZStack {
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            if let visible, coordinator.room?.reactionsEnabled == true {
                let title: LocalizedStringResource = visible.displayName.isEmpty
                    ? "New Reaction"
                    : "\(visible.displayName) reacted"
                Label { Text(title) } icon: { Image(systemName: visible.kind.symbol) }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 12)
                    .background(.regularMaterial, in: .capsule)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(title))
                    .accessibilityIdentifier("watchParty.latestReaction")
                    .allowsHitTesting(false)
            }
        }
        .task(id: coordinator.conversation.latestReaction?.id) {
            guard let reaction = coordinator.conversation.latestReaction else {
                visible = nil
                return
            }
            let remaining = 3 - Date.now.timeIntervalSince(reaction.receivedAt)
            guard remaining > 0 else {
                visible = nil
                return
            }
            withAnimation { visible = reaction }
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            withAnimation { visible = nil }
        }
    }
}

private struct MoonbaseWatchPartyConversationView: View {
    let coordinator: MoonbaseWatchPartyCoordinator

    @State private var draft = ""
    @State private var sending = false
    @State private var failed = false
    @FocusState private var composing: Bool

    var body: some View {
        VStack(spacing: 12) {
            if coordinator.room?.chatEnabled == true {
                chatHistory
            } else {
                Spacer()
            }
            MoonbaseWatchPartyReactionBanner(coordinator: coordinator)
            if failed {
                Text("Couldn’t send to the watch party.").foregroundStyle(.secondary)
            }
            if coordinator.reconnecting { ProgressView("Reconnecting") }
            if coordinator.room?.reactionsEnabled == true { reactionButtons }
            if coordinator.room?.chatEnabled == true { composer }
        }
        .padding(.bottom)
        .navigationTitle("Party Chat")
        .disabled(coordinator.room == nil)
    }

    private var chatHistory: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(coordinator.conversation.entries) { entry in
                        line(entry).id(entry.id)
                    }
                }
                .frame(maxWidth: 660, alignment: .leading)
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: coordinator.conversation.entries.last?.id) { _, id in
                if let id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
            }
            .overlay {
                if coordinator.conversation.entries.isEmpty {
                    ContentUnavailableView("No Messages", systemImage: "bubble.left")
                }
            }
        }
    }

    @ViewBuilder private func line(_ entry: MoonbaseWatchPartyChatEntry) -> some View {
        switch entry.notice {
        case .joined:
            Text("\(entry.displayName) joined the watch party.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .left:
            Text("\(entry.displayName) left the watch party.")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .switched:
            Text("\(entry.displayName) chose \(entry.text).")
                .font(.callout)
                .foregroundStyle(.secondary)
        case nil:
            VStack(alignment: .leading, spacing: 3) {
                if !entry.displayName.isEmpty { Text(verbatim: entry.displayName).font(.caption).foregroundStyle(.secondary) }
                Text(verbatim: entry.text)
                    #if os(iOS)
                    .textSelection(.enabled)
                    #endif
            }
        }
    }

    private var reactionButtons: some View {
        HStack {
            ForEach(MoonbaseWatchPartyReactionKind.allCases, id: \.self) { reaction in
                Button {
                    Task { failed = !(await coordinator.sendReaction(reaction)) }
                } label: {
                    Label(reaction.title, systemImage: reaction.symbol).labelStyle(.iconOnly)
                }
                .accessibilityLabel(Text(reaction.title))
                .accessibilityIdentifier("watchParty.reaction.\(reaction.rawValue)")
            }
        }
        .buttonStyle(.bordered)
        .disabled(coordinator.reconnecting)
        .padding(.horizontal)
    }

    private var composer: some View {
        VStack {
            #if os(tvOS)
            HStack {
                quickReply("Haha")
                quickReply("No way")
                quickReply("Pause please")
                quickReply("Brb")
                quickReply("Again!")
            }
            #endif
            HStack {
                TextField("Send to the party", text: $draft)
                    #if os(iOS)
                    .textFieldStyle(.roundedBorder)
                    #endif
                    .focused($composing)
                    .accessibilityIdentifier("watchParty.chat.input")
                    .onSubmit { send(draft) }
                    .onChange(of: draft) { _, text in draft = MoonbaseWatchPartyConversation.capped(text) }
                Button {
                    send(draft)
                } label: {
                    Label("Send", systemImage: "arrow.up").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("watchParty.chat.send")
                .disabled(MoonbaseWatchPartyConversation.normalized(draft).isEmpty)
            }
        }
        .frame(maxWidth: 700)
        .padding(.horizontal)
        .disabled(sending || coordinator.reconnecting)
    }

    #if os(tvOS)
    private func quickReply(_ title: LocalizedStringResource) -> some View {
        Button { send(String(localized: title)) } label: { Text(title) }
    }
    #endif

    private func send(_ text: String) {
        guard !sending, !MoonbaseWatchPartyConversation.normalized(text).isEmpty else { return }
        sending = true
        Task {
            let sent = await coordinator.sendChat(text)
            if sent {
                if draft == text { draft = "" }
                composing = false
            }
            failed = !sent
            sending = false
        }
    }
}

private extension MoonbaseWatchPartyReactionKind {
    var title: LocalizedStringResource {
        switch self {
        case .love: "Love"
        case .haha: "Laugh"
        case .wow: "Wow"
        case .sad: "Sad"
        case .fire: "Fire"
        case .popcorn: "Popcorn"
        }
    }

    var symbol: String {
        switch self {
        case .love: "heart.fill"
        case .haha: "face.smiling"
        case .wow: "exclamationmark.bubble"
        case .sad: "cloud.rain"
        case .fire: "flame.fill"
        case .popcorn: "popcorn.fill"
        }
    }
}
