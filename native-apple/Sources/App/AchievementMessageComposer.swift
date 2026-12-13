import CryptoKit
import SwiftUI
#if os(iOS)
import PhotosUI
import UniformTypeIdentifiers
#endif

enum AchievementPlainText {
    static let maximumLength = 1_000

    static func caption(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.utf16.count <= maximumLength ? text : nil
    }

    static func normalized(_ value: String) -> String? {
        guard let text = caption(value), !text.isEmpty else { return nil }
        return text
    }
}

enum AchievementTextDeliveryResult: Sendable {
    case sent(AchievementConversationMessage), refused, uncertain
}

enum AchievementMessageMutationResult: Sendable {
    case accepted, refused, uncertain
}

@MainActor
@Observable
final class AchievementMessageDeliveryState {
    enum Issue { case unavailable, refused }
    enum PhotoIssue { case uploadRefused, uploadUnconfirmed, deliveryStopped, deliveryRefused, deliveryUnconfirmed }
    enum EditIssue { case changed, refused, unconfirmed }
    enum DeleteIssue { case changed, refused, unconfirmed }
    enum ClearIssue { case changed, refused, unconfirmed }

    private struct EditVersion: Hashable {
        let id: String
        let text: String
        let editedAt: Date?

        init(_ message: AchievementConversationMessage) {
            id = message.id
            text = message.text
            editedAt = message.editedAt
        }
    }

    private struct PhotoKey: Hashable {
        let threadID: String
        let digest: SHA256.Digest
    }

    private var attemptedPhotoIDs: Set<UUID> = []
    private var photoIssues: [String: (UUID, PhotoIssue)] = [:]
    private var unresolvedPhotos: [PhotoKey: PhotoIssue] = [:]
    private(set) var completedPhotoID: UUID?
    private var drafts: [String: String] = [:]
    private var uncertainTexts: [String: Set<String>] = [:]
    private var issues: [String: Issue] = [:]
    private var editIssues: [String: EditIssue] = [:]
    private var deleteIssues: [String: DeleteIssue] = [:]
    private var clearIssues: [String: ClearIssue] = [:]
    private var unconfirmedEdits: Set<EditVersion> = []
    private var sendingThreadID: String?

    var isSending: Bool { sendingThreadID != nil }

    func draft(for threadID: String) -> String { drafts[threadID] ?? "" }
    func issue(for threadID: String) -> Issue? { issues[threadID] }
    func canAttemptPhoto(_ photo: AchievementOutgoingPhoto, threadID: String) -> Bool {
        !attemptedPhotoIDs.contains(photo.id) && unresolvedPhotos[PhotoKey(threadID: threadID, digest: photo.digest)] == nil
    }

    func photoIssue(for photo: AchievementOutgoingPhoto, threadID: String) -> PhotoIssue? {
        if let (id, issue) = photoIssues[threadID], id == photo.id { return issue }
        return unresolvedPhotos[PhotoKey(threadID: threadID, digest: photo.digest)]
    }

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
        guard let visibility = await verifiedVisibility(thread, inboxID: inboxID, client: client,
                                                         messages: messages, whileCurrent: whileCurrent) else { return nil }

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

    func sendPhoto(_ photo: AchievementOutgoingPhoto, caption: String, to thread: AchievementMessageThread, inboxID: UUID,
                   client: AchievementsClient, messages: AchievementMessagesState,
                   whileCurrent: () -> Bool) async -> AchievementConversationMessage? {
        guard !isSending, canAttemptPhoto(photo, threadID: thread.id), whileCurrent(), !Task.isCancelled,
              let text = AchievementPlainText.caption(draft(for: thread.id)), caption == text else { return nil }
        sendingThreadID = thread.id
        photoIssues[thread.id] = nil
        issues[thread.id] = nil
        defer { sendingThreadID = nil }

        guard await verifiedVisibility(thread, inboxID: inboxID, client: client, messages: messages, whileCurrent: whileCurrent) != nil,
              whileCurrent(), !Task.isCancelled, AchievementPlainText.caption(draft(for: thread.id)) == text else { return nil }
        attemptedPhotoIDs.insert(photo.id)
        let key = PhotoKey(threadID: thread.id, digest: photo.digest)
        let attachmentID: String
        switch await client.uploadMessageAttachment(photo) {
        case .uploaded(let id): attachmentID = id
        case .uncertain:
            unresolvedPhotos[key] = .uploadUnconfirmed
            return nil
        case .refused:
            photoIssues[thread.id] = (photo.id, .uploadRefused)
            return nil
        }

        // The receipt belongs to this confirmed attempt. Revalidate its recipient before using it.
        guard whileCurrent(), !Task.isCancelled, AchievementPlainText.caption(draft(for: thread.id)) == text,
              let visibility = await verifiedVisibility(thread, inboxID: inboxID, client: client, messages: messages,
                                                        whileCurrent: whileCurrent),
              whileCurrent(), !Task.isCancelled, AchievementPlainText.caption(draft(for: thread.id)) == text else {
            unresolvedPhotos[key] = .deliveryStopped
            return nil
        }
        switch await client.sendConversationPhoto(text, attachmentID: attachmentID, to: thread.id) {
        case .refused:
            unresolvedPhotos[key] = .deliveryRefused
            return nil
        case .uncertain:
            unresolvedPhotos[key] = .deliveryUnconfirmed
            return nil
        case .sent(let entry):
            completedPhotoID = photo.id
            if AchievementPlainText.caption(draft(for: thread.id)) == text { drafts[thread.id] = nil }
            guard whileCurrent(), !Task.isCancelled else { return nil }
            let latest = await client.messageThreads()
            guard whileCurrent(), !Task.isCancelled else { return nil }
            messages.updateSummaries(from: latest, for: inboxID, visibility: visibility)
            return whileCurrent() ? entry : nil
        }
    }

    func editIssue(for original: AchievementConversationMessage) -> EditIssue? {
        if unconfirmedEdits.contains(EditVersion(original)) { return .unconfirmed }
        return editIssues[original.id]
    }

    func editMessage(_ original: AchievementConversationMessage, replacement: String, in thread: AchievementMessageThread,
                     inboxID: UUID, limit: Int, client: AchievementsClient, messages: AchievementMessagesState,
                     now: () -> Date = { .now }, whileCurrent: () -> Bool) async -> AchievementConversationMessage? {
        let viewer = client.server.session.userID
        let version = EditVersion(original)
        guard !isSending, !unconfirmedEdits.contains(version), deleteIssue(for: original) != .unconfirmed,
              whileCurrent(), !Task.isCancelled,
              original.threadID == thread.id, original.canEdit(viewer: viewer, now: now()),
              let text = AchievementPlainText.normalized(replacement),
              text != AchievementPlainText.normalized(original.text) else { return nil }
        sendingThreadID = thread.id
        editIssues[original.id] = nil
        defer { sendingThreadID = nil }

        guard await verifiedOriginalHistory(original, in: thread, inboxID: inboxID, limit: limit, client: client,
                                            messages: messages, whileCurrent: whileCurrent) != nil,
              original.canEdit(viewer: viewer, now: now()) else {
            editIssues[original.id] = .changed
            return nil
        }

        if await client.editConversationMessage(original, text: text) == .refused {
            editIssues[original.id] = .refused
            return nil
        }

        // The edit endpoint identifies the message without a conversation ID. Only publish it
        // after the original conversation independently confirms the same message and attachment.
        unconfirmedEdits.insert(version)
        guard let visibility = await verifiedVisibility(thread, inboxID: inboxID, client: client, messages: messages,
                                                        requiresFriendship: false, whileCurrent: whileCurrent),
              let after = await client.messageHistory(thread.id, limit: limit), whileCurrent(), !Task.isCancelled,
              let updated = after.messages.first(where: { $0.confirmsEdit(of: original, text: text) }) else { return nil }
        let latest = await client.messageThreads()
        guard whileCurrent(), !Task.isCancelled else { return nil }
        messages.updateSummaries(from: latest, for: inboxID, visibility: visibility)
        guard whileCurrent() else { return nil }
        unconfirmedEdits.remove(version)
        return updated
    }

    func deleteIssue(for message: AchievementConversationMessage) -> DeleteIssue? { deleteIssues[message.id] }

    func deleteMessage(_ original: AchievementConversationMessage, in thread: AchievementMessageThread, inboxID: UUID,
                       limit: Int, client: AchievementsClient, messages: AchievementMessagesState,
                       whileCurrent: () -> Bool) async -> AchievementConversationMessages? {
        let viewer = client.server.session.userID
        guard !isSending, deleteIssue(for: original) != .unconfirmed, editIssue(for: original) != .unconfirmed,
              original.threadID == thread.id, original.canDelete(viewer: viewer), whileCurrent(), !Task.isCancelled else {
            return nil
        }
        sendingThreadID = thread.id
        deleteIssues[original.id] = nil
        defer { sendingThreadID = nil }

        guard let before = await verifiedOriginalHistory(original, in: thread, inboxID: inboxID, limit: limit,
                                                         client: client, messages: messages, whileCurrent: whileCurrent) else {
            deleteIssues[original.id] = .changed
            return nil
        }
        if await client.deleteConversationMessage(original) == .refused {
            deleteIssues[original.id] = .refused
            return nil
        }

        deleteIssues[original.id] = .unconfirmed
        guard let visibility = await verifiedVisibility(thread, inboxID: inboxID, client: client, messages: messages,
                                                        requiresFriendship: false, whileCurrent: whileCurrent),
              let after = await client.messageHistory(thread.id, limit: limit), whileCurrent(), !Task.isCancelled,
              after.confirmsRemoval(of: original, previous: before, limit: limit),
              let membership = await client.messageConversation(thread.id), whileCurrent(), !Task.isCancelled,
              membership.matches(thread, viewer: viewer) else { return nil }

        let latest = await client.messageThreads()
        guard whileCurrent(), !Task.isCancelled else { return nil }
        messages.updateSummaries(from: latest, for: inboxID, visibility: visibility,
                                  verifiedEmptyThread: after.messages.isEmpty ? thread : nil)
        guard whileCurrent() else { return nil }
        deleteIssues[original.id] = nil
        return after
    }

    func clearIssue(for threadID: String) -> ClearIssue? { clearIssues[threadID] }

    func clearConversation(_ thread: AchievementMessageThread, inboxID: UUID, limit: Int, client: AchievementsClient,
                           messages: AchievementMessagesState,
                           whileCurrent: () -> Bool) async -> AchievementConversationMessages? {
        guard !isSending, clearIssue(for: thread.id) != .unconfirmed, whileCurrent(), !Task.isCancelled else { return nil }
        sendingThreadID = thread.id
        clearIssues[thread.id] = nil
        defer { sendingThreadID = nil }

        guard let before = await verifiedClearPage(thread, inboxID: inboxID, limit: limit, client: client,
                                                   messages: messages, whileCurrent: whileCurrent),
              before.page.serverCount > 0 else {
            clearIssues[thread.id] = .changed
            return nil
        }
        if await client.clearConversation(thread.id) == .refused {
            clearIssues[thread.id] = .refused
            return nil
        }

        // The plugin can acknowledge an absent conversation with a zero count.
        // The same authorized conversation's empty history confirms the result.
        clearIssues[thread.id] = .unconfirmed
        guard let after = await verifiedClearPage(thread, inboxID: inboxID, limit: limit, client: client,
                                                  messages: messages, whileCurrent: whileCurrent),
              after.page.serverCount == 0 else { return nil }
        let latest = await client.messageThreads()
        guard whileCurrent(), !Task.isCancelled else { return nil }
        messages.updateSummaries(from: latest, for: inboxID, visibility: after.visibility, verifiedEmptyThread: thread)
        guard whileCurrent() else { return nil }
        clearIssues[thread.id] = nil
        return after.page
    }

    private func verifiedClearPage(_ thread: AchievementMessageThread, inboxID: UUID, limit: Int, client: AchievementsClient,
                                   messages: AchievementMessagesState, whileCurrent: () -> Bool)
        async -> (page: AchievementConversationMessages, visibility: AchievementMessagesInbox)? {
        guard let visibility = await verifiedVisibility(thread, inboxID: inboxID, client: client, messages: messages,
                                                        requiresFriendship: false, whileCurrent: whileCurrent),
              let page = await client.messageHistory(thread.id, limit: limit), whileCurrent(), !Task.isCancelled,
              page.serverCount == page.messages.count, page.messages.allSatisfy({ $0.threadID == thread.id }),
              let membership = await client.messageConversation(thread.id), whileCurrent(), !Task.isCancelled,
              membership.matches(thread, viewer: client.server.session.userID) else { return nil }
        return (page, visibility)
    }

    private func verifiedOriginalHistory(_ original: AchievementConversationMessage, in thread: AchievementMessageThread,
                                         inboxID: UUID, limit: Int, client: AchievementsClient,
                                         messages: AchievementMessagesState,
                                         whileCurrent: () -> Bool) async -> AchievementConversationMessages? {
        guard await verifiedVisibility(thread, inboxID: inboxID, client: client, messages: messages,
                                       requiresFriendship: false, whileCurrent: whileCurrent) != nil,
              let before = await client.messageHistory(thread.id, limit: limit), whileCurrent(), !Task.isCancelled,
              before.messages.contains(where: { $0.matchesHistorySnapshot(original) }),
              let membership = await client.messageConversation(thread.id), whileCurrent(), !Task.isCancelled,
              membership.matches(thread, viewer: client.server.session.userID) else { return nil }
        return before
    }

    private func verifiedVisibility(_ thread: AchievementMessageThread, inboxID: UUID, client: AchievementsClient,
                                    messages: AchievementMessagesState, requiresFriendship: Bool = true,
                                    whileCurrent: () -> Bool) async -> AchievementMessagesInbox? {
        guard whileCurrent(), !Task.isCancelled, let inbox = messages.inbox, inbox.id == inboxID,
              inbox.stillContains(thread), inbox.canOpen(thread) else { return nil }
        let viewer = client.server.session.userID
        let membership = await client.messageConversation(thread.id)
        guard whileCurrent(), !Task.isCancelled else { return nil }
        guard membership?.matches(thread, viewer: viewer) == true else {
            issues[thread.id] = .unavailable
            return nil
        }
        if requiresFriendship && thread.kind == .dm {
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

        return visibility
    }
}

struct AchievementMessageComposer: View {
    let delivery: AchievementMessageDeliveryState
    let threadID: String
    let profileID: String
    let canSend: Bool
    let send: (String, Bool) -> Void
    let sendPhoto: (AchievementOutgoingPhoto, String) -> Void

    private struct PhotoConfirmation {
        let photo: AchievementOutgoingPhoto
        let caption: String
    }

    @State private var retryText: String?
    @State private var photo: AchievementOutgoingPhoto?
    @State private var photoConfirmation: PhotoConfirmation?
    @State private var confirmsPhoto = false
    @State private var preparingPhoto = false
    @State private var invalidPhoto = false
    #if os(iOS)
    private enum PhotoSelection: Equatable {
        case library(PhotosPickerItem)
        case file(URL, id: UUID)
    }

    @State private var pickerSelection: PhotosPickerItem?
    @State private var photoSelection: PhotoSelection?
    @State private var choosesPhotoFile = false
    @State private var textSelection: TextSelection?
    @FocusState private var composerFocused: Bool
    #endif
    @State private var confirmsRetry = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if tooLong {
                Text("Messages can be up to 1,000 characters.").font(.footnote).foregroundStyle(.secondary)
            } else if let photo, let issue = delivery.photoIssue(for: photo, threadID: threadID) {
                photoIssue(issue)
            } else if photo == nil && delivery.needsRetryConfirmation(for: threadID) {
                Text("Delivery Unconfirmed").font(.subheadline.weight(.semibold))
                Text("Jellyfin may have already received this message.").font(.footnote).foregroundStyle(.secondary)
            } else if let issue = delivery.issue(for: threadID) {
                switch issue {
                case .unavailable: Text("Sending Is Unavailable").font(.footnote).foregroundStyle(.secondary)
                case .refused: Text("Message Couldn’t Be Sent").font(.footnote).foregroundStyle(.secondary)
                }
            }
            #if os(iOS)
            if let photo { photoPreview(photo) }
            if preparingPhoto {
                ProgressView("Preparing Photo").font(.footnote)
            } else if invalidPhoto {
                Text("Choose a PNG, JPEG, GIF or WebP image up to 8 MB.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            #endif
            HStack(alignment: .bottom) {
                #if os(iOS)
                PhotosPicker(selection: $pickerSelection, matching: .images, preferredItemEncoding: .current) {
                    Label("Choose Photo", systemImage: "photo.on.rectangle")
                        .labelStyle(.iconOnly)
                }
                .disabled(!canSend || delivery.isSending || preparingPhoto)
                .accessibilityIdentifier("achievements.messages.choosePhoto")
                Button("Choose Photo from Files", systemImage: "folder") { choosesPhotoFile = true }
                    .labelStyle(.iconOnly)
                    .disabled(!canSend || delivery.isSending || preparingPhoto)
                    .accessibilityIdentifier("achievements.messages.choosePhotoFile")
                AchievementEmojiButton(text: draft, selection: $textSelection, profileID: profileID,
                                       enabled: canSend && !delivery.isSending && !preparingPhoto) {
                    composerFocused = false
                }
                #endif
                field
                    .disabled(delivery.isSending)
                    .accessibilityIdentifier("achievements.messages.composer")
                Button(action: submit) {
                    if delivery.isSending { ProgressView() } else { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                }
                .disabled(!canSubmit)
                .accessibilityLabel(photo == nil && delivery.needsRetryConfirmation(for: threadID) ? Text("Send Again") : Text("Send"))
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
        #if os(iOS)
        .onChange(of: pickerSelection) { _, item in
            if let item { photoSelection = .library(item) }
        }
        .fileImporter(isPresented: $choosesPhotoFile, allowedContentTypes: [.png, .jpeg, .gif, .webP]) { result in
            choosesPhotoFile = false
            guard case .success(let url) = result else { return }
            pickerSelection = nil
            photoSelection = .file(url, id: UUID())
        }
        .task(id: photoSelection) {
            guard let selection = photoSelection else { return }
            await preparePhoto(selection)
        }
        #endif
        .onChange(of: delivery.completedPhotoID) { _, completed in
            if let photo, photo.id == completed { removePhoto() }
        }
        .alert("Send Photo?", isPresented: $confirmsPhoto, presenting: photoConfirmation) { selected in
            Button("Send Photo") {
                photoConfirmation = nil
                sendPhoto(selected.photo, selected.caption)
            }
            Button("Cancel", role: .cancel) { photoConfirmation = nil }
        } message: { _ in
            Text("Add this photo to the current conversation?")
        }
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

    private var canSubmit: Bool {
        guard canSend, !delivery.isSending, !preparingPhoto else { return false }
        if let photo {
            return delivery.canAttemptPhoto(photo, threadID: threadID) && AchievementPlainText.caption(draft.wrappedValue) != nil
        }
        return AchievementPlainText.normalized(draft.wrappedValue) != nil
    }

    @ViewBuilder
    private func photoIssue(_ issue: AchievementMessageDeliveryState.PhotoIssue) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            switch issue {
            case .uploadRefused: Text("Photo Couldn’t Be Uploaded")
            case .uploadUnconfirmed: Text("Photo Upload Unconfirmed")
            case .deliveryStopped: Text("The photo uploaded before the conversation changed.")
            case .deliveryRefused: Text("Photo Message Couldn’t Be Sent")
            case .deliveryUnconfirmed: Text("Photo Delivery Unconfirmed")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    #if os(iOS)
    private func photoPreview(_ photo: AchievementOutgoingPhoto) -> some View {
        HStack {
            Image(photo.preview, scale: 1, label: Text("Photo Preview"))
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 96, maxHeight: 74)
                .accessibilityValue(Text("\(photo.width) by \(photo.height) pixels"))
                .accessibilityIdentifier("achievements.messages.photoDraftPreview")
            Spacer()
            Button("Remove Photo", systemImage: "xmark.circle", role: .destructive) { removePhoto() }
                .labelStyle(.iconOnly)
                .disabled(delivery.isSending || preparingPhoto)
                .accessibilityIdentifier("achievements.messages.removeDraftPhoto")
        }
    }

    private func preparePhoto(_ selection: PhotoSelection) async {
        guard !delivery.isSending else { return }
        photo = nil
        invalidPhoto = false
        preparingPhoto = true
        defer { if selection == photoSelection { preparingPhoto = false } }

        let prepared: AchievementOutgoingPhoto?
        switch selection {
        case .library(let item):
            prepared = try? await item.loadTransferable(type: AchievementOutgoingPhoto.self)
        case .file(let url, _):
            prepared = await Task.detached(priority: .userInitiated) {
                try? AchievementOutgoingPhoto.prepareFile(url)
            }.value
        }
        guard !Task.isCancelled, selection == photoSelection else { return }
        photo = prepared
        invalidPhoto = prepared == nil
    }
    #endif

    private func removePhoto() {
        photo = nil
        invalidPhoto = false
        #if os(iOS)
        pickerSelection = nil
        photoSelection = nil
        #endif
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
        TextField("Message", text: draft, selection: $textSelection, axis: .vertical)
            .lineLimit(1...4)
            .textFieldStyle(.roundedBorder)
            .focused($composerFocused)
        #else
        TextField("Message", text: draft)
        #endif
    }

    private func submit() {
        guard canSubmit else { return }
        if let photo, let caption = AchievementPlainText.caption(draft.wrappedValue) {
            photoConfirmation = PhotoConfirmation(photo: photo, caption: caption)
            confirmsPhoto = true
            return
        }
        guard let text = AchievementPlainText.normalized(draft.wrappedValue) else { return }
        if delivery.needsRetryConfirmation(for: threadID) {
            retryText = text
            confirmsRetry = true
        } else {
            send(text, false)
        }
    }
}
