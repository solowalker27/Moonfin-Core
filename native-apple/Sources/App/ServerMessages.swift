import Foundation
import Observation

struct ServerMessage: Codable, Equatable, Identifiable, Sendable {
    enum Color: String, Codable, Sendable { case green, red, yellow, blue, white }
    enum Delivery: String, Codable, Sendable { case inbox, popup }

    let id: String
    let title: String
    let body: String
    let color: Color
    let delivery: Delivery
    let actionLabel: String?
    let actionURL: URL?
    let createdAt: Date?

    init?(object: [String: Any]) {
        func value(_ key: String) -> String {
            let pascal = key.prefix(1).uppercased() + key.dropFirst()
            return ((object[key] ?? object[pascal]) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let id = value("id")
        let title = value("title")
        let body = value("body")
        guard !id.isEmpty, !title.isEmpty || !body.isEmpty else { return nil }
        self.id = id
        self.title = title
        self.body = body
        color = Color(rawValue: value("color").lowercased()) ?? .white
        delivery = Delivery(rawValue: value("delivery").lowercased()) ?? .inbox
        let label = value("actionLabel")
        actionLabel = label.isEmpty ? nil : label
        actionURL = Self.webURL(value("actionUrl"))
        let timestamp = value("createdUtc")
        createdAt = try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)
    }

    static func webURL(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("\\"), !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let address = URLComponents(string: text),
              let scheme = address.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = address.host, !host.isEmpty, address.user == nil, address.password == nil else { return nil }
        return address.url
    }
}

enum ServerMessagesError: Error {
    case denied, unavailable, malformed
}

struct ServerMessagesClient {
    typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)
    let server: MediaServer
    var companion: PlexMoonbaseCompanion? = nil
    var transport: Transport = MediaServer.response(for:)

    func fetch() async throws -> [ServerMessage]? {
        let path = ["Moonfin", "Messages"]
        let data: Data
        let response: HTTPURLResponse
        if server.session.kind == .plex {
            guard let result = try await companion?.send(path, method: "GET", body: nil, account: server.session) else { return nil }
            (data, response) = result
        } else {
            let request = try server.request(path: path)
            (data, response) = try await transport(request)
        }

        switch response.statusCode {
        case 200: return try Self.decode(data)
        case 404, 405, 501: return nil
        case 401, 403: throw ServerMessagesError.denied
        default: throw ServerMessagesError.unavailable
        }
    }

    static func decode(_ data: Data) throws -> [ServerMessage] {
        guard data.count <= 512 * 1_024 else { throw ServerMessagesError.malformed }
        let payload = try JSONSerialization.jsonObject(with: data)
        let envelope = payload as? [String: Any]
        guard let entries = (payload as? [Any]) ?? ((envelope?["items"] ?? envelope?["Items"]) as? [Any]) else {
            throw ServerMessagesError.malformed
        }
        var seen = Set<String>()
        return entries.compactMap { ($0 as? [String: Any]).flatMap(ServerMessage.init(object:)) }
            .filter { seen.insert($0.id).inserted }
    }
}

@MainActor @Observable
final class ServerMessageInbox {
    private struct Cache: Codable {
        var messages: [ServerMessage] = []
        var read: Set<String> = []
    }

    static let showHomeButtonKey = "showServerMessagesButton"
    let scope: String

    private let key: String
    private let defaults: UserDefaults
    private let fetch: () async throws -> [ServerMessage]?
    private var cache: Cache
    private(set) var isRefreshing = false
    private(set) var isUnsupported = false

    init(scope: String, defaults: UserDefaults = .standard, fetch: @escaping () async throws -> [ServerMessage]?) {
        self.scope = scope
        key = "moonfin.serverMessages." + scope
        self.defaults = defaults
        self.fetch = fetch
        cache = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) } ?? Cache()
    }

    var messages: [ServerMessage] { cache.messages }
    var unreadCount: Int { messages.count(where: { !isRead($0.id) }) }
    var pendingPopups: [ServerMessage] { messages.filter { $0.delivery == .popup && !isRead($0.id) } }

    func isRead(_ id: String) -> Bool { cache.read.contains(id) }

    func markRead(_ ids: [String]) {
        cache.read.formUnion(ids)
        cache.read.formIntersection(cache.messages.map(\.id))
        persist()
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let result = try await fetch()
            try Task.checkCancellation()
            isUnsupported = result == nil
            guard let result else { return }
            cache.messages = result
            cache.read.formIntersection(result.map(\.id))
            persist()
        } catch ServerMessagesError.denied where !Task.isCancelled {
            cache = Cache()
            isUnsupported = true
            persist()
        } catch {
            // Offline and failed requests leave the last successfully fetched inbox available.
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(cache) { defaults.set(data, forKey: key) }
    }
}
