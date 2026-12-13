import CoreGraphics
import Foundation

struct AchievementsOverview: Sendable {
    let summary: AchievementSummary?
    let rank: AchievementRank?
    let badges: [AchievementBadge]
    let quests: AchievementQuests?
    let completion: [AchievementLibraryCompletion.Row]
    let leaderboard: [AchievementStanding]
}

enum AchievementQuestRerollResult: Sendable {
    case rerolled(AchievementQuestRerollReply), alreadyUsed, unavailable, failed
}

struct AchievementShopSnapshot: Sendable {
    let inventory: AchievementPowerUpInventory?
    let catalog: AchievementShopCatalog?
}

enum AchievementPowerUpMutationResult<Receipt: Sendable>: Sendable {
    case accepted(Receipt), refused(String?), unavailable, failed
}

typealias AchievementShopPurchaseResult = AchievementPowerUpMutationResult<AchievementShopPurchaseReceipt>
typealias AchievementPowerUpActivationResult = AchievementPowerUpMutationResult<AchievementPowerUpActivationReceipt>

struct AchievementsClient: Sendable {
    enum Endpoint {
        case publicConfig, loginPing, summary, rank, badges, quests, completion, leaderboard, records, watchClock, serverStats
        case chase(String), recap(AchievementRecapPeriod), rerollQuests(AchievementQuestPeriod)
        case friendPrivacy, saveFriendPrivacy(Data)
        case blockedUsers, blockUser(String), unblockUser(String)
        case messageThreads, messageConversation(String), messageHistory(String, limit: Int), messageAttachment(String)
        case messageSend(String, text: String), messageSendPhoto(String, text: String, attachmentID: String)
        case messageEdit(String, text: String), messageDelete(String), messageClear(String)
        case uploadMessageAttachment(AchievementOutgoingPhoto)
        case startDirectConversation(String), createMessageGroup(AchievementGroupDraft)
        case renameMessageGroup(String, title: String), addMessageGroupMember(String, person: String)
        case removeMessageGroupMember(String, person: String), leaveMessageGroup(String)
        case friends, acceptFriend(String), friendDirectory, sendFriend(String), friendCard(String), removeFriend(String)
        case shopCatalog, powerUpInventory, purchasePowerUp(String), activatePowerUp(AchievementPowerUp)
    }

    private struct ShopOrder: Encodable {
        let itemID: String
        enum CodingKeys: String, CodingKey { case itemID = "ItemId" }
    }

    private struct PowerUpRefusal: Decodable {
        let message: String?
        enum CodingKeys: String, CodingKey { case message = "Message" }
    }

    let server: MediaServer
    var transport: @Sendable (URLRequest) async throws -> Data = MediaServer.sendRequest
    var attachmentTransport: @Sendable (URLRequest) async throws -> AchievementChatPhotoPresentation = { try await AchievementPhotoReader.read($0) }
    var chatMutationTransport: @Sendable (URLRequest) async throws -> Data = { try await AchievementsClient.chatMutationData($0) }
    var powerUpMutationTransport: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse) = MediaServer.response(for:)

    func request(_ endpoint: Endpoint) throws -> URLRequest {
        let session = server.session
        guard session.kind == .jellyfin, !session.token.isEmpty, !session.userID.isEmpty else {
            throw MediaServerError.invalidURL
        }
        let root = ["Plugins", "AchievementBadges"]
        let user = root + ["users", session.userID]
        let path: [String]
        var method = "GET"
        var query: [URLQueryItem] = []
        var body: Data?
        var multipartType: String?
        switch endpoint {
        case .publicConfig: path = root + ["public-config"]
        case .loginPing:
            path = user + ["login-ping"]
            method = "POST"
        case .summary: path = user + ["summary"]
        case .rank: path = user + ["rank"]
        case .badges: path = user
        case .quests: path = user + ["quests"]
        case .records: path = user + ["records"]
        case .watchClock: path = user + ["watch-clock"]
        case .serverStats: path = root + ["server", "stats"]
        case .friends: path = user + ["friends"]
        case .messageThreads: path = user + ["messages", "threads"]
        case .startDirectConversation(let partner):
            guard AchievementDirectoryPerson.isValid(partner),
                  AchievementFriendRequest.key(for: partner) != AchievementFriendRequest.key(for: session.userID) else {
                throw MediaServerError.invalidURL
            }
            path = user + ["messages", partner]
            query = [URLQueryItem(name: "limit", value: "1")]
        case .messageConversation(let id):
            guard AchievementDirectoryPerson.isValid(id) else { throw MediaServerError.invalidURL }
            path = user + ["conversations", id]
        case .messageHistory(let id, let limit):
            guard AchievementDirectoryPerson.isValid(id), (1...500).contains(limit) else { throw MediaServerError.invalidURL }
            path = user + ["conversations", id, "messages"]
            query = [URLQueryItem(name: "limit", value: String(limit))]
        case .createMessageGroup(let draft):
            guard !draft.members.contains(AchievementFriendRequest.key(for: session.userID)) else {
                throw MediaServerError.invalidURL
            }
            path = user + ["conversations"]
            method = "POST"
            body = try JSONEncoder().encode(draft)
        case .renameMessageGroup(let id, let draft):
            guard AchievementDirectoryPerson.isValid(id), let title = AchievementGroupInfoState.normalized(draft) else {
                throw MediaServerError.invalidURL
            }
            path = user + ["conversations", id, "rename"]
            method = "POST"
            body = try JSONEncoder().encode(["Title": title])
        case .addMessageGroupMember(let id, let person), .removeMessageGroupMember(let id, let person):
            guard AchievementDirectoryPerson.isValid(id), AchievementDirectoryPerson.isValid(person),
                  AchievementFriendRequest.key(for: person) != AchievementFriendRequest.key(for: session.userID) else {
                throw MediaServerError.invalidURL
            }
            path = user + ["conversations", id, "members", person]
            if case .removeMessageGroupMember = endpoint { method = "DELETE" } else { method = "POST" }
        case .leaveMessageGroup(let id):
            guard AchievementDirectoryPerson.isValid(id), AchievementFriendRequest.isValid(session.userID) else {
                throw MediaServerError.invalidURL
            }
            path = user + ["conversations", id, "members", session.userID]
            method = "DELETE"
        case .messageAttachment(let id):
            guard AchievementChatPhoto.isValidAttachmentID(id) else { throw MediaServerError.invalidURL }
            path = root + ["attachments", id]
        case .uploadMessageAttachment(let photo):
            let boundary = "Moonfin-" + UUID().uuidString
            var form = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(photo.filename)\"\r\n".utf8)
            form.append(Data("Content-Type: \(photo.mime)\r\n\r\n".utf8))
            form.append(photo.bytes)
            form.append(Data("\r\n--\(boundary)--\r\n".utf8))
            path = user + ["attachments"]
            method = "POST"
            body = form
            multipartType = "multipart/form-data; boundary=\(boundary)"
        case .messageSendPhoto(let id, let caption, let attachmentID):
            guard AchievementDirectoryPerson.isValid(id), AchievementDirectoryPerson.isValid(attachmentID),
                  let text = AchievementPlainText.caption(caption) else { throw MediaServerError.invalidURL }
            path = user + ["conversations", id, "messages"]
            method = "POST"
            body = try JSONEncoder().encode(["Text": text, "AttachmentId": attachmentID])
        case .messageClear(let id):
            guard AchievementDirectoryPerson.isValid(id) else { throw MediaServerError.invalidURL }
            path = user + ["conversations", id, "clear"]
            method = "DELETE"
        case .messageDelete(let id):
            guard AchievementDirectoryPerson.isValid(id) else { throw MediaServerError.invalidURL }
            path = user + ["messages", "by-id", id]
            method = "DELETE"
        case .messageEdit(let id, let draft):
            guard AchievementDirectoryPerson.isValid(id), let text = AchievementPlainText.normalized(draft) else {
                throw MediaServerError.invalidURL
            }
            path = user + ["messages", id]
            method = "PATCH"
            body = try JSONEncoder().encode(["Text": text])
        case .messageSend(let id, let draft):
            guard AchievementDirectoryPerson.isValid(id), let text = AchievementPlainText.normalized(draft) else {
                throw MediaServerError.invalidURL
            }
            path = user + ["conversations", id, "messages"]
            method = "POST"
            body = try JSONEncoder().encode(["Text": text])
        case .blockedUsers: path = user + ["blocked"]
        case .blockUser(let id), .unblockUser(let id):
            guard AchievementDirectoryPerson.isValid(id),
                  AchievementFriendRequest.key(for: id) != AchievementFriendRequest.key(for: session.userID) else {
                throw MediaServerError.invalidURL
            }
            path = user + ["block", id]
            if case .blockUser = endpoint { method = "POST" } else { method = "DELETE" }
        case .friendPrivacy: path = user + ["preferences"]
        case .saveFriendPrivacy(let document):
            path = user + ["preferences"]
            method = "POST"
            body = document
        case .friendDirectory: path = user + ["directory"]
        case .friendCard(let id):
            guard AchievementDirectoryPerson.isValid(id),
                  AchievementFriendRequest.key(for: id) != AchievementFriendRequest.key(for: session.userID) else {
                throw MediaServerError.invalidURL
            }
            path = root + ["profiles", id, "summary"]
        case .sendFriend(let id):
            guard AchievementDirectoryPerson.isValid(id),
                  AchievementFriendRequest.key(for: id) != AchievementFriendRequest.key(for: session.userID) else {
                throw MediaServerError.invalidURL
            }
            path = user + ["friends", id]
            method = "POST"
        case .acceptFriend(let id), .removeFriend(let id):
            guard AchievementFriendRequest.isValid(id),
                  AchievementFriendRequest.key(for: id) != AchievementFriendRequest.key(for: session.userID) else {
                throw MediaServerError.invalidURL
            }
            if case .acceptFriend = endpoint {
                path = user + ["friends", id, "accept"]
                method = "POST"
            } else {
                path = user + ["friends", id]
                method = "DELETE"
            }
        case .shopCatalog: path = root + ["shop", "catalog"]
        case .powerUpInventory: path = user + ["powerups"]
        case .purchasePowerUp(let id):
            guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MediaServerError.invalidURL }
            path = user + ["shop", "purchase"]
            method = "POST"
            body = try JSONEncoder().encode(ShopOrder(itemID: id))
        case .activatePowerUp(let type):
            guard type.supportsManualActivation else { throw MediaServerError.invalidURL }
            path = user + ["powerups", "use", type.rawValue]
            method = "POST"
        case .rerollQuests(let period):
            path = user + ["quests", period.rawValue, "reroll"]
            method = "POST"
        case .completion: path = user + ["library-completion"]
        case .leaderboard:
            path = root + ["leaderboard"]
            query = [URLQueryItem(name: "limit", value: "10")]
        case .recap(let period):
            path = user + ["recap"]
            query = [URLQueryItem(name: "period", value: period.rawValue)]
        case .chase(let id):
            guard !id.isEmpty else { throw MediaServerError.invalidURL }
            path = user + ["chase", id]
            query = [URLQueryItem(name: "limit", value: "10")]
        }
        var request = try server.request(path: path, query: query, method: method, body: body)
        request.timeoutInterval = endpoint.isProbe ? 8 : 15
        if let multipartType { request.setValue(multipartType, forHTTPHeaderField: "Content-Type") }
        switch endpoint {
        case .uploadMessageAttachment, .messageSendPhoto, .messageEdit, .messageDelete, .messageClear:
            request.httpShouldHandleCookies = false
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        default: break
        }
        if case .messageAttachment = endpoint {
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.httpShouldHandleCookies = false
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            request.setValue("image/png, image/jpeg, image/gif, image/webp", forHTTPHeaderField: "Accept")
        }
        return request
    }

    func friends(simpleMode: Bool = false) async -> AchievementFriendsList? {
        guard var result = await read(.friends, as: AchievementFriendsList.self) else { return nil }
        result.scope(to: server.session.userID, simpleMode: simpleMode)
        return result
    }

    func friendCard(_ id: String) async -> AchievementPublicFriendProfile? {
        guard let profile = await read(.friendCard(id), as: AchievementPublicFriendProfile.self),
              profile.matches(id), !Task.isCancelled else { return nil }
        return profile
    }

    func friendMedia(_ id: String) async -> MediaItem? {
        guard server.session.kind == .jellyfin, !server.session.token.isEmpty, !server.session.userID.isEmpty,
              AchievementDirectoryPerson.isValid(id), !Task.isCancelled,
              let item = try? await server.item(id), !Task.isCancelled,
              AchievementFriendRequest.key(for: item.id) == AchievementFriendRequest.key(for: id) else { return nil }
        return item
    }

    struct StartedDirectConversation: Decodable, Sendable {
        let id: String
        private let messages: [IgnoredMessage]
        var isEmpty: Bool { messages.isEmpty }

        enum CodingKeys: String, CodingKey { case id = "ConversationId", messages = "Messages" }
        private struct IgnoredMessage: Decodable, Sendable {}
    }

    // The legacy provider route creates a DM if necessary and can mark any
    // existing inbound messages read. Call only after explicit confirmation.
    func startDirectConversation(_ partner: String) async -> StartedDirectConversation? {
        guard let reply = await read(.startDirectConversation(partner), as: StartedDirectConversation.self),
              AchievementDirectoryPerson.isValid(reply.id) else { return nil }
        return reply
    }

    func createMessageGroup(_ draft: AchievementGroupDraft) async -> AchievementGroupCreationReceipt {
        struct Reply: Decodable {
            let success: Bool
            let conversation: AchievementMessageConversation?
            enum CodingKeys: String, CodingKey { case success = "Success", conversation = "Conversation" }
        }
        guard !Task.isCancelled, let request = try? request(.createMessageGroup(draft)) else { return .declined }
        do {
            let body = try await transport(request)
            let reply = try JSONDecoder().decode(Reply.self, from: body)
            guard reply.success else { return .declined }
            guard let conversation = reply.conversation else { return .uncertain }
            return .created(conversation)
        } catch MediaServerError.http(404), MediaServerError.http(429) {
            return .declined
        } catch {
            return .uncertain
        }
    }

    func renameMessageGroup(_ id: String, title: String) async -> AchievementGroupMutationReceipt {
        await groupMutation(.renameMessageGroup(id, title: title))
    }

    func addMessageGroupMember(_ id: String, person: String) async -> AchievementGroupMutationReceipt {
        await groupMutation(.addMessageGroupMember(id, person: person))
    }

    func removeMessageGroupMember(_ id: String, person: String) async -> AchievementGroupMutationReceipt {
        await groupMutation(.removeMessageGroupMember(id, person: person))
    }

    func leaveMessageGroup(_ id: String) async -> AchievementGroupMutationReceipt {
        await groupMutation(.leaveMessageGroup(id))
    }

    private func groupMutation(_ endpoint: Endpoint) async -> AchievementGroupMutationReceipt {
        struct Reply: Decodable {
            let success: Bool
            enum CodingKeys: String, CodingKey { case success = "Success" }
        }
        guard !Task.isCancelled, let request = try? request(endpoint) else { return .declined }
        do {
            let body = try await transport(request)
            return try JSONDecoder().decode(Reply.self, from: body).success ? .accepted : .declined
        } catch MediaServerError.http(404), MediaServerError.http(429) {
            return .declined
        } catch {
            return .uncertain
        }
    }

    func messageThreads() async -> AchievementMessageThreadList? {
        await read(.messageThreads, as: AchievementMessageThreadList.self)
    }

    enum MessageConversationStatus {
        case available(AchievementMessageConversation), notAccessible, unavailable
    }

    func messageConversation(_ id: String) async -> AchievementMessageConversation? {
        guard case .available(let conversation) = await messageConversationStatus(id) else { return nil }
        return conversation
    }

    func messageConversationStatus(_ id: String) async -> MessageConversationStatus {
        struct Reply: Decodable {
            let success: Bool
            let conversation: AchievementMessageConversation?
            let message: String?
            enum CodingKeys: String, CodingKey { case success = "Success", conversation = "Conversation", message = "Message" }
        }
        guard let reply = await read(.messageConversation(id), as: Reply.self) else { return .unavailable }
        if reply.success, let conversation = reply.conversation { return .available(conversation) }
        if !reply.success, reply.message == "Not found or not a participant." { return .notAccessible }
        return .unavailable
    }

    func messageAttachment(_ id: String) async -> AchievementChatPhotoPresentation? {
        guard !Task.isCancelled, let request = try? request(.messageAttachment(id)) else { return nil }
        return try? await attachmentTransport(request)
    }

    // This route marks the selected conversation's inbound messages read.
    func messageHistory(_ id: String, limit: Int) async -> AchievementConversationMessages? {
        await read(.messageHistory(id, limit: limit), as: AchievementConversationMessages.self)
    }

    enum AttachmentUploadResult: Sendable {
        case uploaded(String), refused, uncertain
    }

    func uploadMessageAttachment(_ photo: AchievementOutgoingPhoto) async -> AttachmentUploadResult {
        struct Receipt: Decodable {
            let id: String
            let uploadedBy: String
            let mimeType: String
            let sizeBytes: Int
        }
        struct Reply: Decodable {
            let success: Bool
            let attachment: Receipt?
            enum CodingKeys: String, CodingKey { case success = "Success", attachment = "Attachment" }
        }

        guard !Task.isCancelled, let request = try? request(.uploadMessageAttachment(photo)) else { return .refused }
        do {
            let data = try await chatMutationTransport(request)
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard reply.success else { return .refused }
            guard let receipt = reply.attachment, AchievementDirectoryPerson.isValid(receipt.id),
                  AchievementFriendRequest.key(for: receipt.uploadedBy) == AchievementFriendRequest.key(for: server.session.userID),
                  receipt.mimeType == photo.mime, receipt.sizeBytes == photo.bytes.count else { return .uncertain }
            return .uploaded(receipt.id)
        } catch MediaServerError.http(let status) where [400, 401, 403, 404, 413, 415, 422, 429].contains(status) {
            return .refused
        } catch {
            return .uncertain
        }
    }

    func sendConversationPhoto(_ caption: String, attachmentID: String, to id: String) async -> AchievementTextDeliveryResult {
        struct Reply: Decodable {
            let success: Bool
            let sent: AchievementConversationMessage?
            enum CodingKeys: String, CodingKey { case success = "Success", sent = "Sent" }
        }
        guard !Task.isCancelled, let text = AchievementPlainText.caption(caption),
              let request = try? request(.messageSendPhoto(id, text: text, attachmentID: attachmentID)) else { return .refused }
        do {
            let data = try await chatMutationTransport(request)
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard reply.success else { return .refused }
            guard let sent = reply.sent, sent.threadID == id, sent.text == text, sent.attachmentID == attachmentID,
                  sent.senderID == AchievementFriendRequest.key(for: server.session.userID) else { return .uncertain }
            return .sent(sent)
        } catch MediaServerError.http(let status) where [400, 401, 403, 404, 413, 415, 422, 429].contains(status) {
            return .refused
        } catch {
            return .uncertain
        }
    }

    func editConversationMessage(_ original: AchievementConversationMessage, text: String) async -> AchievementMessageMutationResult {
        struct Reply: Decodable {
            let success: Bool
            let updated: AchievementConversationMessage?
            enum CodingKeys: String, CodingKey { case success = "Success", updated = "Updated" }
        }
        guard !Task.isCancelled, original.senderID == AchievementFriendRequest.key(for: server.session.userID),
              let text = AchievementPlainText.normalized(text),
              let request = try? request(.messageEdit(original.id, text: text)) else { return .refused }
        do {
            let data = try await chatMutationTransport(request)
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard reply.success else { return .refused }
            return reply.updated?.confirmsEdit(of: original, text: text) == true ? .accepted : .uncertain
        } catch MediaServerError.http(let status) where [400, 401, 403, 404, 422, 429].contains(status) {
            return .refused
        } catch {
            return .uncertain
        }
    }

    func deleteConversationMessage(_ original: AchievementConversationMessage) async -> AchievementMessageMutationResult {
        struct Reply: Decodable {
            let success: Bool
            enum CodingKeys: String, CodingKey { case success = "Success" }
        }
        guard !Task.isCancelled, original.canDelete(viewer: server.session.userID),
              let request = try? request(.messageDelete(original.id)) else { return .refused }
        do {
            let data = try await chatMutationTransport(request)
            return try JSONDecoder().decode(Reply.self, from: data).success ? .accepted : .refused
        } catch MediaServerError.http(let status) where [400, 401, 403, 404, 422, 429].contains(status) {
            return .refused
        } catch {
            return .uncertain
        }
    }

    func clearConversation(_ id: String) async -> AchievementMessageMutationResult {
        struct Reply: Decodable {
            let success: Bool
            let deleted: Int?
            enum CodingKeys: String, CodingKey { case success = "Success", deleted = "Deleted" }
        }
        guard !Task.isCancelled, let request = try? request(.messageClear(id)) else { return .refused }
        do {
            let data = try await chatMutationTransport(request)
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard reply.success else { return .refused }
            return reply.deleted.map { $0 > 0 } == true ? .accepted : .uncertain
        } catch MediaServerError.http(let status) where [400, 401, 403, 404, 422, 429].contains(status) {
            return .refused
        } catch {
            return .uncertain
        }
    }

    private static func chatMutationData(_ request: URLRequest) async throws -> Data {
        let (body, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { body.task.cancel() }
        guard response.url == request.url else { throw MediaServerError.invalidResponse }
        guard response.statusCode == 200 else { throw MediaServerError.http(response.statusCode) }
        return try await withTaskCancellationHandler {
            try await MediaServer.readBoundedBody(body, expectedLength: response.expectedContentLength, limit: 65_536,
                                                  oversizedError: MediaServerError.invalidResponse)
        } onCancel: {
            body.task.cancel()
        }
    }

    func sendConversationText(_ draft: String, to id: String) async -> AchievementTextDeliveryResult {
        struct Reply: Decodable {
            let success: Bool
            let sent: AchievementConversationMessage?
            enum CodingKeys: String, CodingKey { case success = "Success", sent = "Sent" }
        }
        guard !Task.isCancelled, let text = AchievementPlainText.normalized(draft),
              let request = try? request(.messageSend(id, text: text)) else { return .refused }
        do {
            let data = try await transport(request)
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard reply.success else { return .refused }
            guard let sent = reply.sent, sent.threadID == id, sent.text == text,
                  sent.senderID == AchievementFriendRequest.key(for: server.session.userID) else { return .uncertain }
            return .sent(sent)
        } catch MediaServerError.http(429) {
            return .refused
        } catch {
            return .uncertain
        }
    }

    func blockedUsers() async -> AchievementBlockedUsers? {
        await read(.blockedUsers, as: AchievementBlockedUsers.self)?.excluding(server.session.userID)
    }

    func updateBlock(_ change: AchievementBlockChange) async -> Bool {
        await friendWrite(change.blocks ? .blockUser(change.id) : .unblockUser(change.id))
    }

    func friendPrivacy() async -> AchievementFriendPrivacy? {
        guard !Task.isCancelled, let request = try? request(.friendPrivacy),
              let data = try? await transport(request), !Task.isCancelled else { return nil }
        return try? AchievementFriendPrivacy(data: data)
    }

    func saveFriendPrivacy(_ document: Data) async -> Bool { await friendWrite(.saveFriendPrivacy(document)) }

    func friendDirectory() async -> AchievementFriendDirectory? {
        await read(.friendDirectory, as: AchievementFriendDirectory.self)
    }

    func acceptFriend(_ id: String) async -> Bool { await friendWrite(.acceptFriend(id)) }
    func sendFriend(_ id: String) async -> Bool { await friendWrite(.sendFriend(id)) }
    func removeFriend(_ id: String) async -> Bool { await friendWrite(.removeFriend(id)) }

    private func friendWrite(_ endpoint: Endpoint) async -> Bool {
        struct Reply: Decodable {
            let success: Bool
            enum CodingKeys: String, CodingKey { case success = "Success" }
        }
        return await read(endpoint, as: Reply.self)?.success == true
    }

    func configuration() async -> AchievementConfiguration? {
        await read(.publicConfig, as: AchievementConfiguration.self)
    }

    func recordLogin() async {
        _ = try? await server.send(request(.loginPing))
    }

    func overview(configuration: AchievementConfiguration) async -> AchievementsOverview? {
        async let summary = read(.summary, as: AchievementSummary.self)
        async let rank = read(.rank, as: AchievementRank.self)
        async let badges = read(.badges, as: [AchievementBadge].self)
        async let quests = configuration.showsQuests ? read(.quests, as: AchievementQuests.self) : nil
        async let completion = read(.completion, as: AchievementLibraryCompletion.self)
        async let leaderboard = configuration.showsLeaderboard ? read(.leaderboard, as: [AchievementStanding].self) : nil
        let result = await (summary: summary, rank: rank, badges: badges, quests: quests,
                            completion: completion, leaderboard: leaderboard)
        guard result.summary != nil || result.rank != nil || result.badges != nil else { return nil }
        var seen: Set<String> = []
        return AchievementsOverview(summary: result.summary, rank: result.rank,
                                    badges: (result.badges ?? []).filter { !$0.id.isEmpty && seen.insert($0.id).inserted },
                                    quests: result.quests, completion: result.completion?.rows ?? [],
                                    leaderboard: (result.leaderboard ?? []).filter { !$0.id.isEmpty && !$0.name.isEmpty })
    }

    func chase(for badge: AchievementBadge) async -> AchievementChase? {
        guard badge.canShowChase else { return nil }
        return await read(.chase(badge.id), as: AchievementChase.self)
    }

    func recap(for period: AchievementRecapPeriod) async -> AchievementRecap? {
        await read(.recap(period), as: AchievementRecap.self)
    }

    func stats(configuration: AchievementConfiguration) async -> AchievementStats {
        async let records = read(.records, as: AchievementStatCounters.self)
        async let watchClock = read(.watchClock, as: AchievementStatCounters.self)
        async let server = configuration.showsServerStats ? read(.serverStats, as: AchievementServerStats.self) : nil
        return await AchievementStats(records: records, watchClock: watchClock, server: server)
    }

    func shop(includesCatalog: Bool) async -> AchievementShopSnapshot {
        async let inventory = read(.powerUpInventory, as: AchievementPowerUpInventory.self)
        async let catalog = includesCatalog ? read(.shopCatalog, as: AchievementShopCatalog.self) : nil
        return await AchievementShopSnapshot(inventory: inventory, catalog: catalog)
    }

    func purchasePowerUp(_ itemID: String) async -> AchievementShopPurchaseResult {
        await mutatePowerUp(.purchasePowerUp(itemID), as: AchievementShopPurchaseReceipt.self)
    }

    func activatePowerUp(_ type: AchievementPowerUp) async -> AchievementPowerUpActivationResult {
        await mutatePowerUp(.activatePowerUp(type), as: AchievementPowerUpActivationReceipt.self)
    }

    private func mutatePowerUp<Receipt: Decodable & Sendable>(
        _ endpoint: Endpoint, as type: Receipt.Type
    ) async -> AchievementPowerUpMutationResult<Receipt> {
        guard !Task.isCancelled else { return .failed }
        do {
            let (data, response) = try await powerUpMutationTransport(request(endpoint))
            switch response.statusCode {
            case 200..<300: return .accepted(try JSONDecoder().decode(type, from: data))
            case 400: return .refused((try? JSONDecoder().decode(PowerUpRefusal.self, from: data))?.message)
            case 404: return .unavailable
            default: return .failed
            }
        } catch {
            return .failed
        }
    }

    func rerollQuests(for period: AchievementQuestPeriod) async -> AchievementQuestRerollResult {
        guard !Task.isCancelled else { return .failed }
        do {
            let data = try await transport(request(.rerollQuests(period)))
            return .rerolled(try JSONDecoder().decode(AchievementQuestRerollReply.self, from: data))
        } catch MediaServerError.http(429) {
            return .alreadyUsed
        } catch MediaServerError.http(404) {
            return .unavailable
        } catch {
            return .failed
        }
    }

    private func read<Value: Decodable & Sendable>(_ endpoint: Endpoint, as type: Value.Type) async -> Value? {
        guard !Task.isCancelled, let request = try? request(endpoint), let data = try? await transport(request) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

private extension AchievementsClient.Endpoint {
    var isProbe: Bool {
        if case .publicConfig = self { return true }
        return false
    }
}
