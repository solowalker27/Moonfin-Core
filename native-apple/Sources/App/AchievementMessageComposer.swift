import SwiftUI

enum AchievementPlainText {
    static let maximumLength = 1_000

    static func normalized(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.utf16.count <= maximumLength ? text : nil
    }
}

enum AchievementTextDeliveryResult: Sendable {
    case sent(AchievementConversationMessage), refused, uncertain
}

@MainActor
@Observable
final class AchievementMessageDeliveryState {
    enum Issue { case unavailable, refused }

    private var drafts: [String: String] = [:]
    private var uncertainTexts: [String: Set<String>] = [:]
    private var issues: [String: Issue] = [:]
    private var sendingThreadID: String?

    var isSending: Bool { sendingThreadID != nil }

    func draft(for threadID: String) -> String { drafts[threadID] ?? "" }
    func issue(for threadID: String) -> Issue? { issues[threadID] }

    func setDraft(_ draft: String, for threadID: String) {
        drafts[threadID] = draft.isEmpty ? nil : draft
        issues[threadID] = nil
    }

    func needsRetryConfirmation(for threadID: String) -> Bool {
        guard let text = AchievementPlainText.normalized(draft(for: threadID)) else { return false }
        return uncertainTexts[threadID]?.contains(text) == true
    }

    func send(_ thread: AchievementMessageThread, inboxID: UUID, client: AchievementsClient,
              messages: AchievementMessagesState, expectedText: String? = nil, allowingDuplicateRisk: Bool,
              whileCurrent: () -> Bool) async -> AchievementConversationMessage? {
        guard !isSending, whileCurrent(), !Task.isCancelled, let inbox = messages.inbox, inbox.id == inboxID,
              inbox.stillContains(thread), inbox.canOpen(thread), let text = AchievementPlainText.normalized(draft(for: thread.id)),
              expectedText == nil || expectedText == text,
              allowingDuplicateRisk || !needsRetryConfirmation(for: thread.id) else { return nil }
        sendingThreadID = thread.id
        issues[thread.id] = nil
        defer { sendingThreadID = nil }
        let viewer = client.server.session.userID
        let membership = await client.messageConversation(thread.id)
        guard whileCurrent(), !Task.isCancelled else { return nil }
        guard membership?.matches(thread, viewer: viewer) == true else {
            issues[thread.id] = .unavailable
            return nil
        }
        if thread.kind == .dm {
            let friends = await client.friends()
            guard whileCurrent(), !Task.isCancelled else { return nil }
            guard let partner = thread.directPartnerID, friends?.friends.contains(where: { $0.id == partner }) == true else {
                issues[thread.id] = .unavailable
                return nil
            }
        }
        async let blockedRequest = client.blockedUsers()
        async let directoryRequest = client.friendDirectory()
        let (blocked, directory) = await (blockedRequest, directoryRequest)
        guard whileCurrent(), !Task.isCancelled else { return nil }
        let visibility = AchievementMessagesInbox(threads: [thread],
            names: AchievementMessagesInbox.names(from: directory, excluding: viewer), blocked: blocked)
        messages.updateSummaries(from: nil, for: inboxID, visibility: visibility)
        guard blocked != nil, visibility.canOpen(thread), whileCurrent(), !Task.isCancelled else {
            issues[thread.id] = .unavailable
            return nil
        }

        switch await client.sendConversationText(text, to: thread.id) {
        case .refused:
            issues[thread.id] = .refused
            return nil
        case .uncertain:
            uncertainTexts[thread.id, default: []].insert(text)
            return nil
        case .sent(let entry):
            uncertainTexts[thread.id]?.remove(text)
            if AchievementPlainText.normalized(draft(for: thread.id)) == text { drafts[thread.id] = nil }
            guard whileCurrent(), !Task.isCancelled else { return nil }
            let latest = await client.messageThreads()
            guard whileCurrent(), !Task.isCancelled else { return nil }
            messages.updateSummaries(from: latest, for: inboxID, visibility: visibility)
            return whileCurrent() ? entry : nil
        }
    }
}

struct AchievementMessageComposer: View {
    let delivery: AchievementMessageDeliveryState
    let threadID: String
    let canSend: Bool
    let send: (String, Bool) -> Void
    @State private var retryText: String?
    @State private var confirmsRetry = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if tooLong {
                Text("Messages can be up to 1,000 characters.").font(.footnote).foregroundStyle(.secondary)
            } else if delivery.needsRetryConfirmation(for: threadID) {
                Text("Delivery Unconfirmed").font(.subheadline.weight(.semibold))
                Text("Jellyfin may have already received this message.").font(.footnote).foregroundStyle(.secondary)
            } else if let issue = delivery.issue(for: threadID) {
                switch issue {
                case .unavailable: Text("Sending Is Unavailable").font(.footnote).foregroundStyle(.secondary)
                case .refused: Text("Message Couldn’t Be Sent").font(.footnote).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .bottom) {
                field
                    .disabled(delivery.isSending)
                    .accessibilityIdentifier("achievements.messages.composer")
                Button(action: submit) {
                    if delivery.isSending { ProgressView() } else { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                }
                .disabled(!canSend || delivery.isSending || AchievementPlainText.normalized(draft.wrappedValue) == nil)
                .accessibilityLabel(delivery.needsRetryConfirmation(for: threadID) ? Text("Send Again") : Text("Send"))
                .accessibilityIdentifier("achievements.messages.send")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        #if os(iOS)
        .background(.bar)
        #else
        .background(.regularMaterial)
        #endif
        .alert("Send this message again?", isPresented: $confirmsRetry) {
            Button("Send Again") {
                if let retryText { send(retryText, true) }
                retryText = nil
            }
            Button("Cancel", role: .cancel) { retryText = nil }
        } message: {
            Text("Jellyfin may have already received this message.")
        }
    }

    private var draft: Binding<String> {
        Binding(get: { delivery.draft(for: threadID) }, set: { delivery.setDraft($0, for: threadID) })
    }

    private var tooLong: Bool {
        draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > AchievementPlainText.maximumLength
    }

    @ViewBuilder
    private var field: some View {
        #if os(iOS)
        TextField("Message", text: draft, axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
        #else
        TextField("Message", text: draft)
        #endif
    }

    private func submit() {
        guard canSend, !delivery.isSending, let text = AchievementPlainText.normalized(draft.wrappedValue) else { return }
        if delivery.needsRetryConfirmation(for: threadID) {
            retryText = text
            confirmsRetry = true
        } else {
            send(text, false)
        }
    }
}
